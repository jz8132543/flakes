"""Focused mocked Admin REST tests for the DeepSeek Harness Keycloak client."""

import copy
import importlib.util
from pathlib import Path
import unittest
from urllib import parse


helper = (
    Path(__file__).resolve().parents[1]
    / "nixos/modules/services/cortendesk/scripts/keycloak-client.py"
)
spec = importlib.util.spec_from_file_location("dsh_keycloak", helper)
oidc = importlib.util.module_from_spec(spec)
spec.loader.exec_module(oidc)


class MockAPI:
    def __init__(self):
        self.client = None
        self.secret = None
        self.requests = []

    def call(self, method, path, body=None):
        self.requests.append((method, path, copy.deepcopy(body)))
        if path.startswith("/clients?"):
            query = parse.parse_qs(parse.urlsplit(path).query)
            self.assert_query(query)
            return [] if self.client is None else [{"id": self.client["id"], "clientId": "deepseek-harness"}]
        if method == "POST" and path == "/clients":
            self.client = {**copy.deepcopy(body), "id": "dsh/client"}
            self.secret = self.client.pop("secret")
            return None
        assert path == "/clients/dsh%2Fclient" or path == "/clients/dsh%2Fclient/client-secret", path
        if path.endswith("/client-secret"):
            return {"value": self.secret}
        if method == "PUT":
            self.client = copy.deepcopy(body)
            self.client["id"] = "dsh/client"
            self.secret = self.client.pop("secret")
            return None
        assert method == "GET"
        return copy.deepcopy(self.client)

    @staticmethod
    def assert_query(query):
        assert query["clientId"] == ["deepseek-harness"]
        assert query["search"] == ["false"]


class DshKeycloakTests(unittest.TestCase):
    origin = "https://dsh.dora.im"
    callback = origin + "/oauth2/callback"
    secret = "client-secret-without-real-credentials"

    def apply(self, api, **kwargs):
        oidc.reconcile(
            api,
            self.origin,
            "deepseek-harness",
            self.secret,
            client_name="DeepSeek Harness",
            redirect_uris=[self.callback],
            reconcile_scopes=False,
            include_logout_redirect=False,
            **kwargs,
        )

    def test_create_is_confidential_pkce_standard_flow_only(self):
        api = MockAPI()
        self.apply(api)
        client = api.client
        self.assertEqual(client["clientId"], "deepseek-harness")
        self.assertEqual(client["name"], "DeepSeek Harness")
        self.assertFalse(client["publicClient"])
        self.assertEqual(client["clientAuthenticatorType"], "client-secret")
        self.assertTrue(client["standardFlowEnabled"])
        for key in (
            "implicitFlowEnabled",
            "directAccessGrantsEnabled",
            "serviceAccountsEnabled",
        ):
            self.assertFalse(client[key])
        self.assertEqual(client["redirectUris"], [self.callback])
        self.assertEqual(client["webOrigins"], [self.origin])
        self.assertEqual(client["attributes"]["pkce.code.challenge.method"], "S256")
        self.assertNotIn("post.logout.redirect.uris", client["attributes"])
        self.assertNotIn("/client-scopes", " ".join(path for _, path, _ in api.requests))

    def test_drift_is_reconciled_without_touching_realm_scopes(self):
        api = MockAPI()
        self.apply(api)
        api.client["publicClient"] = True
        api.client["redirectUris"] = [self.origin + "/*"]
        api.client["webOrigins"] = ["*"]
        api.client["attributes"]["pkce.code.challenge.method"] = "plain"
        api.client["attributes"]["unrelated"] = "retain"
        api.secret = "old-secret"
        api.requests.clear()

        self.apply(api)

        self.assertFalse(api.client["publicClient"])
        self.assertEqual(api.client["redirectUris"], [self.callback])
        self.assertEqual(api.client["webOrigins"], [self.origin])
        self.assertEqual(api.client["attributes"]["pkce.code.challenge.method"], "S256")
        self.assertEqual(api.client["attributes"]["unrelated"], "retain")
        self.assertEqual(api.secret, self.secret)
        self.assertTrue(any(method == "PUT" for method, _, _ in api.requests))
        self.assertNotIn("/client-scopes", " ".join(path for _, path, _ in api.requests))

    def test_validate_only_never_writes_and_rejects_drift(self):
        api = MockAPI()
        self.apply(api)
        api.requests.clear()
        oidc.reconcile(
            api,
            self.origin,
            "deepseek-harness",
            self.secret,
            client_name="DeepSeek Harness",
            redirect_uris=[self.callback],
            reconcile_scopes=False,
            include_logout_redirect=False,
            validate_only=True,
        )
        self.assertTrue(all(method == "GET" for method, _, _ in api.requests))

        api.client["webOrigins"] = ["*"]
        api.requests.clear()
        with self.assertRaises(oidc.ReconcileError):
            oidc.reconcile(
                api,
                self.origin,
                "deepseek-harness",
                self.secret,
                client_name="DeepSeek Harness",
                redirect_uris=[self.callback],
                reconcile_scopes=False,
                validate_only=True,
            )
        self.assertTrue(all(method == "GET" for method, _, _ in api.requests))

    def test_validate_only_refuses_to_create_missing_client(self):
        api = MockAPI()
        with self.assertRaises(oidc.ReconcileError):
            self.apply(api, validate_only=True)
        self.assertTrue(all(method == "GET" for method, _, _ in api.requests))


if __name__ == "__main__":
    unittest.main()
