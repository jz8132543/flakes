<?php

// Version-bound application adapter: v1.24.0 has no declarative settings CLI.
// Run as the image's www-data after entrypoint migrations and /health/live.
declare(strict_types=1);

use App\Models\Setting;
use App\Models\Strategy;
use App\Models\StrategyRevision;
use App\Models\User;
use App\Services\ServerLink;
use App\Support\IceServers;
use Illuminate\Contracts\Console\Kernel;
use Illuminate\Support\Facades\Crypt;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;

try {
    if (trim((string) file_get_contents('/app/VERSION')) !== '1.24.0') {
        throw new RuntimeException('unsupported application version');
    }
    $settings = json_decode(file_get_contents('/run/cortendesk/bootstrap.json'), true, 512, JSON_THROW_ON_ERROR);
    require '/app/vendor/autoload.php';
    $app = require '/app/bootstrap/app.php';
    $app->make(Kernel::class)->bootstrap();
    // The image's file-session default cannot revoke sessions by user_id.
    if (config('session.driver') !== 'database' || ! ServerLink::configured()) {
        throw new RuntimeException('session or server-link configuration missing');
    }
    $files = array_map(fn ($file) => pathinfo($file, PATHINFO_FILENAME), glob('/app/database/migrations/*.php'));
    if (array_diff($files, $app->make('migration.repository')->getRan()) !== []) {
        throw new RuntimeException('database migrations not complete');
    }
    $ice = IceServers::normalize(implode(',', $settings['iceServers']));
    if ($ice === null || $ice === '' || ! str_starts_with($ice, 'stun:')) {
        throw new RuntimeException('explicit ICE list required');
    }
    if ($settings['adminEmail'] !== null && ! filter_var($settings['adminEmail'], FILTER_VALIDATE_EMAIL)) {
        throw new RuntimeException('invalid verified email');
    }

    DB::transaction(function () use ($settings, $ice): void {
        $user = User::query()->where('username', 'i')->lockForUpdate()->first();
        if ($user === null) {
            if (User::query()->exists()) {
                throw new RuntimeException('existing database has no managed administrator');
            }
            $user = User::create([
                'username' => 'i', 'name' => 'Administrator',
                'password' => $settings['adminPassword'], 'is_admin' => true, 'is_active' => true,
            ]);
        }
        if ($user->isSsoProvisioned()) {
            throw new RuntimeException('managed administrator must retain local login');
        }
        $rotated = ! Hash::check($settings['adminPassword'], $user->password);
        if ($rotated) {
            $user->password = $settings['adminPassword'];
            // Includes client tokens, DB sessions, trusted browsers and remember-me.
            $user->revokeAllAccess();
            // Upstream's reset helper leaves automation tokens alive. Rotation
            // also closes this route and any already-authorized client SSO poll.
            $user->apiTokens()->delete();
            DB::table('oidc_auth_requests')->where('user_id', $user->id)->delete();
            DB::table('password_resets')->where('user_id', $user->id)->delete();
            if ($user->email) {
                DB::table('password_reset_tokens')->where('email', $user->email)->delete();
            }
        }
        $user->is_admin = true;
        $user->is_active = true;
        // Never guess an email or replace an existing issuer/sub association.
        if ($settings['adminEmail'] !== null && ! $user->isSsoLinked()) {
            $user->email = $settings['adminEmail'];
        }
        if ($user->isDirty()) {
            $user->save();
        }

        $values = [
            'server_access_mode' => 'approved',
            'server_ip_match' => '0',
            'require_device_approval' => '1',
            'auto_approve_signed_in' => '1',
            'id_server' => $settings['idServer'],
            'relay_server' => $settings['relayServer'],
            'relay_servers' => json_encode([['address' => $settings['relayServer'], 'geo' => '']], JSON_THROW_ON_ERROR),
            'public_key' => $settings['publicKey'],
            'webclient_webrtc' => '0',
            'webclient_ice_servers' => $ice,
            'rdgen_url' => '',
            'oidc_enabled' => '1',
            'oidc_discovery_url' => $settings['issuer'],
            'oidc_client_id' => $settings['clientId'],
            'oidc_scopes' => 'openid email profile',
            'oidc_new_user_policy' => 'deny',
            'oidc_default_admin' => '0',
            'oidc_require_verified_email' => '1',
            'oidc_disable_local_login' => '0',
        ];
        foreach ($values as $key => $value) {
            if (Setting::get($key) !== $value) {
                Setting::put($key, $value);
            }
        }
        $encrypted = Setting::get('oidc_client_secret');
        // A stale APP_KEY must fail rather than treating undecipherable data as
        // a legacy plaintext secret and silently overwriting it.
        if ($encrypted === null || Crypt::decryptString($encrypted) !== $settings['oidcSecret']) {
            Setting::put('oidc_client_secret', Crypt::encryptString($settings['oidcSecret']));
        }

        Strategy::query()->orderBy('id')->lockForUpdate()->get(['id']);
        $strategy = Strategy::query()->firstOrNew(['name' => 'Declarative ICE']);
        $displaced = Strategy::query()->where('is_default', true)
            ->whereKeyNot($strategy->id ?: 0)->get();
        $strategy->fill(['enabled' => true, 'is_default' => true, 'enforce' => true]);
        $strategy->setOptions(array_replace($strategy->optionMap(), ['ice-servers' => $ice]));
        if (($strategy->optionMap()['ice-servers'] ?? '') !== $ice) {
            throw new RuntimeException('ICE policy rejected');
        }
        if (! $strategy->exists || $strategy->isDirty()) {
            $strategy->save();
            $revision = StrategyRevision::capture($strategy, $user->id, 'Reconciled declarative ICE');
            $strategy->forceFill(['active_revision_id' => $revision->id])->saveQuietly();
            foreach ($displaced as $previous) {
                $previous->refresh();
                $revision = StrategyRevision::capture($previous, $user->id, 'Default moved to declarative ICE');
                $previous->forceFill(['active_revision_id' => $revision->id])->saveQuietly();
            }
        }
    });
    $policy = app(ServerLink::class)->policy();
    if ($policy['mode'] !== 'approved' || $policy['ip_match'] !== false) {
        throw new RuntimeException('approved policy not ready');
    }
    fwrite(STDOUT, "CortenDesk administrator, settings and approved-only policy reconciled\n");
} catch (Throwable $error) {
    // Database errors may contain bound values. Never emit the exception text.
    fwrite(STDERR, "CortenDesk bootstrap failed; verify pinned schema, runtime credentials and configuration\n");
    exit(1);
}
