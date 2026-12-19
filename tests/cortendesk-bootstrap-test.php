<?php

declare(strict_types=1);

// Destructive TEST fixture only: mount the pinned image's app at /app inside
// an isolated namespace, a disposable SQLite DB and writable bootstrap.json at
// /run/cortendesk, and the production adapter at /bootstrap.php. Supply APP_KEY,
// SESSION_DRIVER=database, CORTENDESK_SERVER_SECRET and SQLite environment.
// Run PHP artisan migrations in this fixture; never bind production state.
use App\Models\ClientToken;
use App\Models\Setting;
use App\Models\Strategy;
use App\Models\User;
use Illuminate\Contracts\Console\Kernel;
use Illuminate\Support\Facades\Crypt;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;

if (getenv('CORTENDESK_DISPOSABLE_TEST') !== '1' || getenv('DB_CONNECTION') !== 'sqlite') {
    throw new RuntimeException('requires explicitly disposable isolated SQLite fixture');
}
require '/app/vendor/autoload.php';
$app = require '/app/bootstrap/app.php';
$app->make(Kernel::class)->bootstrap();
function ensure($condition): void
{
    if (! $condition) {
        throw new RuntimeException('fixture assertion failed');
    }
}
function bootstrapRun(bool $success = true): void
{
    exec(escapeshellarg(PHP_BINARY).' /bootstrap.php 2>&1', $output, $result);
    ensure(($result === 0) === $success);
}
$settings = json_decode(file_get_contents('/run/cortendesk/bootstrap.json'), true, 512, JSON_THROW_ON_ERROR);
$app->make(Kernel::class)->call('migrate', ['--force' => true]);
ensure(User::count() === 0);
bootstrapRun();
ensure(User::count() === 1);
$user = User::where('username', 'i')->firstOrFail();
ensure($user->is_admin && $user->is_active && $user->email === null);
ensure(Hash::check($settings['adminPassword'], $user->password));
ensure(Setting::get('server_access_mode') === 'approved' && Setting::get('server_ip_match') === '0');
ensure(Setting::get('webclient_webrtc') === '0');
ensure(Setting::get('require_device_approval') === '1' && Setting::get('auto_approve_signed_in') === '1');
ensure(Setting::get('oidc_new_user_policy') === 'deny' && Setting::get('oidc_disable_local_login') === '0');
ensure(Crypt::decryptString(Setting::get('oidc_client_secret')) === $settings['oidcSecret']);
ensure(Strategy::where('is_default', true)->firstOrFail()->optionMap()['ice-servers'] === implode(',', $settings['iceServers']));
$user->forceFill(['totp_secret' => 'retained-test-totp', 'totp_enabled' => true, 'oidc_iss' => $settings['issuer'], 'oidc_sub' => 'retained-sub', 'email' => 'verified@example.invalid'])->save();
$other = User::create(['username' => 'runtime-user', 'password' => 'retained test account']);
ClientToken::issue($user);
DB::table('sessions')->insert(['id' => 'browser-session', 'user_id' => $user->id, 'payload' => 'test', 'last_activity' => time()]);
DB::table('api_tokens')->insert(['name' => 'test', 'token_hash' => str_repeat('a', 64), 'token_prefix' => 'test', 'user_id' => $user->id, 'permissions' => '{}']);
$before = $user->fresh()->getRawOriginal();
$count = DB::table('strategy_revisions')->count();
$secret = Setting::get('oidc_client_secret');
bootstrapRun();
ensure($before === $user->fresh()->getRawOriginal());
ensure(ClientToken::count() === 1 && DB::table('sessions')->count() === 1 && DB::table('api_tokens')->count() === 1);
ensure($count === DB::table('strategy_revisions')->count() && $secret === Setting::get('oidc_client_secret'));
$settings['adminPassword'] = "rotated'\" test\ncredential\n";
$settings['adminEmail'] = 'must-not-rebind@example.invalid';
file_put_contents('/run/cortendesk/bootstrap.json', json_encode($settings, JSON_THROW_ON_ERROR));
bootstrapRun();
$user = $user->fresh();
ensure(Hash::check($settings['adminPassword'], $user->password));
ensure($user->totp_secret === 'retained-test-totp' && $user->totp_enabled && $user->oidc_sub === 'retained-sub' && $user->email === 'verified@example.invalid');
ensure($user->getRawOriginal('totp_secret') === $before['totp_secret']);
ensure(ClientToken::count() === 0 && DB::table('sessions')->count() === 0 && DB::table('api_tokens')->count() === 0);
ensure(User::find($other->id) !== null && User::count() === 2);
ensure($user->remember_token !== $before['remember_token']);
$ice = Setting::get('webclient_ice_servers');
$settings['iceServers'] = [];
file_put_contents('/run/cortendesk/bootstrap.json', json_encode($settings, JSON_THROW_ON_ERROR));
bootstrapRun(false);
ensure(Setting::get('webclient_ice_servers') === $ice);
fwrite(STDOUT, "PASS fresh administrator, idempotence, credential rotation, retained 2FA/OIDC and empty ICE refusal\n");
