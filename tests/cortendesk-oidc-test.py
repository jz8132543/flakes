"""Mocked Admin API regression coverage, not real OIDC login acceptance."""

import contextlib
import copy
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock
from urllib import error, parse

helper = (
    Path(sys.argv[1])
    if len(sys.argv) > 1
    else (
        Path(__file__).resolve().parents[1]
        / "nixos/modules/services/cortendesk/scripts/keycloak-client.py"
    )
)
spec = importlib.util.spec_from_file_location("cortendesk_oidc", helper)
oidc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oidc)
sys.argv = sys.argv[:1]


class MockAPI:
    def __init__(self, client_id="cortendesk"):
        self.client_id = client_id
        self.client = None
        self.secret = None
        self.default = []
        self.optional = []
        self.requests = []
        self.duplicate = False
        self.race = False
        self.scope_catalog = [
            {"id": "email/id", "name": "email", "protocol": "openid-connect"},
            {"id": "profile", "name": "profile", "protocol": "openid-connect"},
            {"id": "roles", "name": "roles", "protocol": "openid-connect"},
        ]

    def call(self, method, path, body=None):
        self.requests.append((method, path, copy.deepcopy(body)))
        if path == "/client-scopes":
            return copy.deepcopy(self.scope_catalog)
        if path.startswith("/clients?"):
            query = parse.parse_qs(parse.urlsplit(path).query)
            assert query["clientId"] == [self.client_id]
            assert query["search"] == ["false"]
            if self.client is None:
                return []
            results = [{"id": self.client["id"], "clientId": self.client_id}]
            return results * (2 if self.duplicate else 1)
        if method == "POST" and path == "/clients":
            self.client = {**copy.deepcopy(body), "id": "client/id"}
            self.secret = self.client.pop("secret")
            self.default = copy.deepcopy(self.scope_catalog[:2])
            if self.race:
                raise oidc.ApiError(409)
            return None
        assert path.startswith("/clients/client%2Fid"), path
        suffix = path.removeprefix("/clients/client%2Fid")
        if suffix == "/client-secret":
            return {"value": self.secret}
        for kind in ("default", "optional"):
            prefix = f"/{kind}-client-scopes"
            if suffix == prefix:
                return copy.deepcopy(getattr(self, kind))
            if suffix.startswith(prefix + "/"):
                identifier = parse.unquote(suffix.removeprefix(prefix + "/"))
                assigned = getattr(self, kind)
                if method == "DELETE":
                    setattr(
                        self,
                        kind,
                        [scope for scope in assigned if scope["id"] != identifier],
                    )
                else:
                    assert method == "PUT"
                    assigned.append(
                        next(
                            scope
                            for scope in self.scope_catalog
                            if scope["id"] == identifier
                        )
                    )
                return None
        assert suffix == "", suffix
        if method == "PUT":
            self.client.update(copy.deepcopy(body))
            self.secret = self.client.pop("secret")
            return None
        assert method == "GET"
        return copy.deepcopy(self.client)


class ReconcileTests(unittest.TestCase):
    origin = "https://rustdesk.dora.im"
    secret = "quotes'\" slash\\ spaces\nnew line\tunicode-\u4e2d"

    def apply(self, api):
        oidc.reconcile(api, self.origin, api.client_id, self.secret)

    def test_create_exact_security_and_idempotence(self):
        api = MockAPI()
        self.apply(api)
        self.assertEqual(api.secret, self.secret)
        self.assertEqual(
            api.client["redirectUris"],
            [
                self.origin + "/login/oidc/callback",
                self.origin + "/login/oidc/client-callback",
            ],
        )
        self.assertEqual(api.client["attributes"]["pkce.code.challenge.method"], "S256")
        self.assertEqual(
            api.client["attributes"]["post.logout.redirect.uris"],
            self.origin + "/login",
        )
        for name in (
            "publicClient",
            "implicitFlowEnabled",
            "directAccessGrantsEnabled",
            "serviceAccountsEnabled",
            "fullScopeAllowed",
        ):
            self.assertIs(api.client[name], False)
        self.assertIs(api.client["standardFlowEnabled"], True)
        self.assertEqual({scope["name"] for scope in api.default}, {"email", "profile"})
        self.assertEqual(api.optional, [])
        api.requests.clear()
        api.client["redirectUris"].reverse()
        self.apply(api)
        self.assertTrue(all(method == "GET" for method, _, _ in api.requests))

    def test_update_drift_secret_rotation_and_scope_removal(self):
        api = MockAPI()
        self.apply(api)
        api.client["publicClient"] = True
        api.client["redirectUris"] = [self.origin + "/*"]
        api.client["attributes"]["pkce.code.challenge.method"] = "plain"
        api.client["attributes"]["unrelated"] = "retain"
        api.secret = None
        api.default = [api.scope_catalog[2]]
        api.optional = [api.scope_catalog[0]]
        self.apply(api)
        self.assertEqual(api.secret, self.secret)
        self.assertFalse(api.client["publicClient"])
        self.assertEqual(api.client["attributes"]["unrelated"], "retain")
        self.assertEqual({s["name"] for s in api.default}, {"email", "profile"})
        self.assertEqual(api.optional, [])

    def test_duplicate_id_refuses_write(self):
        api = MockAPI()
        self.apply(api)
        api.duplicate = True
        api.requests.clear()
        with self.assertRaises(oidc.ReconcileError):
            self.apply(api)
        self.assertTrue(all(method == "GET" for method, _, _ in api.requests))

    def test_missing_or_ambiguous_scope_refuses_write(self):
        for catalog in ([], MockAPI().scope_catalog * 2):
            api = MockAPI()
            api.scope_catalog = catalog
            with self.assertRaises(oidc.ReconcileError):
                self.apply(api)
            self.assertTrue(all(method == "GET" for method, _, _ in api.requests))

    def test_create_race_requeries_and_reconciles(self):
        api = MockAPI()
        api.race = True
        self.apply(api)
        self.assertEqual(api.secret, self.secret)
        self.assertEqual(sum(method == "POST" for method, _, _ in api.requests), 1)

    def test_url_query_and_path_escaping(self):
        api = MockAPI('corten desk&"/another?')
        self.apply(api)
        self.assertTrue(any("client%2Fid" in path for _, path, _ in api.requests))
        self.assertEqual(
            oidc.urls("https://sso.dora.im/auth/realms/users/", self.origin),
            (
                "https://sso.dora.im/auth/admin/realms/users",
                self.origin,
            ),
        )
        for issuer, origin in (
            ("http://sso.dora.im/realms/users", self.origin),
            ("https://sso.dora.im/realms/master", self.origin),
            ("https://sso.dora.im/realms/users", "https://user:pass@host"),
            ("https://sso.dora.im/realms/users", self.origin + "/*"),
            ("https://sso.dora.im/realms/users?query", self.origin),
        ):
            with self.assertRaises(oidc.ReconcileError):
                oidc.urls(issuer, origin)

    def test_verify_detects_refused_update(self):
        api = MockAPI()
        self.apply(api)
        api.client["publicClient"] = True
        real_call = api.call

        def ignore_put(method, path, body=None):
            if method == "PUT" and path == "/clients/client%2Fid":
                return None
            return real_call(method, path, body)

        api.call = ignore_put
        with self.assertRaises(oidc.ReconcileError):
            self.apply(api)

    def test_private_file_preserves_secret_and_rejects_permissions(self):
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "credential"
            path.write_text(self.secret)
            path.chmod(0o600)
            self.assertEqual(oidc.private_text(path), self.secret)
            path.chmod(0o644)
            with self.assertRaises(oidc.ReconcileError):
                oidc.private_text(path)
            path.chmod(0o600)
            path.write_text("")
            with self.assertRaises(oidc.ReconcileError):
                oidc.private_text(path)


class TransportTests(unittest.TestCase):
    def api(self):
        return oidc.AdminAPI(
            "https://sso.dora.im/admin/realms/users", "private-token", attempts=3
        )

    def test_bounded_wait_and_no_write_retry(self):
        for method, attempts in (("GET", 3), ("POST", 1), ("PUT", 1)):
            api = self.api()
            with mock.patch.object(
                api.opener, "open", side_effect=error.URLError("secret-echo")
            ) as opened, mock.patch.object(oidc.time, "sleep") as sleep:
                with self.assertRaises(oidc.ReconcileError):
                    api.call(method, "/clients")
                self.assertEqual(opened.call_count, attempts)
                self.assertEqual(sleep.call_count, attempts - 1)
                self.assertEqual(opened.call_args.kwargs["timeout"], 10)

    def test_http_errors_bounded_and_unauthorized_immediate(self):
        for status, count in ((503, 3), (401, 1), (403, 1), (400, 1), (302, 1)):
            api = self.api()
            errors = [
                error.HTTPError(
                    "private", status, "secret-echo", {}, io.BytesIO(b"secret-echo")
                )
                for _ in range(count)
            ]
            with mock.patch.object(
                api.opener, "open", side_effect=errors
            ) as opened, mock.patch.object(oidc.time, "sleep"):
                with self.assertRaises(oidc.ApiError) as raised:
                    api.call("GET", "/clients")
                self.assertNotIn("secret-echo", str(raised.exception))
                self.assertEqual(opened.call_count, count)

    def test_serialization_and_no_redirect(self):
        api = self.api()
        response = mock.MagicMock()
        response.__enter__.return_value.read.return_value = b"{}"
        secret = 'quote" backslash\\\nnew line'
        with mock.patch.object(api.opener, "open", return_value=response) as opened:
            api.call("PUT", "/clients/id", {"secret": secret})
        req = opened.call_args.args[0]
        self.assertEqual(json.loads(req.data)["secret"], secret)
        self.assertEqual(req.get_header("Authorization"), "Bearer private-token")
        self.assertIsNone(
            oidc.NoRedirect().redirect_request(
                req, None, 302, "", {}, "https://evil.invalid"
            )
        )

    def test_invalid_json_and_oversize_response_are_safe_errors(self):
        for payload in (b"secret-echo-not-json", b"x" * 1048577):
            api = self.api()
            response = mock.MagicMock()
            response.__enter__.return_value.read.return_value = payload
            with mock.patch.object(api.opener, "open", return_value=response):
                with self.assertRaises(oidc.ReconcileError) as raised:
                    api.call("GET", "/clients")
            self.assertNotIn("secret-echo", str(raised.exception))

    def test_invalid_bounds_and_tokens(self):
        for kwargs in (
            {"attempts": 0},
            {"attempts": 61},
            {"timeout": float("nan")},
            {"interval": 0},
        ):
            with self.assertRaises(oidc.ReconcileError):
                oidc.AdminAPI("https://host", "token", **kwargs)
        with self.assertRaises(oidc.ReconcileError):
            oidc.AdminAPI("https://host", "injected\nheader")

    def test_cli_failure_does_not_log_credentials_or_api_error(self):
        captured = io.StringIO()
        args = [
            "--issuer",
            "https://sso.dora.im/realms/users",
            "--origin",
            "https://rustdesk.dora.im",
            "--client-secret-file",
            "secret-file",
            "--admin-token-file",
            "token-file",
        ]
        with mock.patch.object(
            oidc,
            "private_text",
            side_effect=["private-token\n", "private-client-secret"],
        ), mock.patch.object(
            oidc,
            "reconcile",
            side_effect=oidc.ReconcileError(
                "private-token private-client-secret server-echo"
            ),
        ), contextlib.redirect_stderr(
            captured
        ):
            self.assertEqual(oidc.main(args), 1)
        for secret in (
            "private-token",
            "private-client-secret",
            "server-echo",
            "secret-file",
            "token-file",
        ):
            self.assertNotIn(secret, captured.getvalue())


if __name__ == "__main__":
    unittest.main()
