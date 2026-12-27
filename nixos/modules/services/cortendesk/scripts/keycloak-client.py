"""Reconcile one Keycloak OIDC client through the supported Admin REST API.

An operator must separately obtain a short-lived bearer token authorized to
query/manage clients and, when requested, view client scopes in the existing
users realm. No bootstrap password, database access, user creation, or token
acquisition occurs here. Inputs containing credentials are private runtime
files, never arguments.
"""

import argparse
import hmac
import http.client
import json
import math
import os
from pathlib import Path
import stat
import sys
import time
from urllib import error, parse, request


class ReconcileError(Exception):
    pass


class ApiError(ReconcileError):
    def __init__(self, status):
        self.status = status
        super().__init__(f"Keycloak Admin API returned HTTP {status}")


class NoRedirect(request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # Never forward the bearer token to an HTTP redirect target.
        return None


def private_text(path):
    try:
        with Path(path).open("rb") as source:
            info = os.fstat(source.fileno())
            if (
                not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.geteuid()
                or info.st_mode & 0o077
                or info.st_size > 65536
            ):
                raise ReconcileError(
                    "Credential file must be private and owned by the invoking user"
                )
            value = source.read(65537).decode("utf-8")
        if not value or len(value.encode("utf-8")) > 65536 or "\0" in value:
            raise ReconcileError("Credential file is empty or invalid")
        return value
    except (OSError, UnicodeError):
        raise ReconcileError("Cannot read private credential file") from None


def urls(issuer, origin):
    issuer = issuer.rstrip("/")
    parsed = parse.urlsplit(issuer)
    app = parse.urlsplit(origin)
    for url in (parsed, app):
        if (
            url.scheme != "https"
            or not url.hostname
            or "@" in url.netloc
            or url.query
            or url.fragment
            or any(c.isspace() for c in url.geturl())
            or "*" in url.geturl()
        ):
            raise ReconcileError("Issuer and origin must be exact HTTPS URLs")
    if not parsed.path.endswith("/realms/users") or app.path not in ("", "/"):
        raise ReconcileError(
            "Expected the existing users realm and a bare application origin"
        )
    admin = issuer.removesuffix("/realms/users") + "/admin/realms/users"
    return admin, origin.rstrip("/")


class AdminAPI:
    def __init__(self, base, token, attempts=12, interval=1, timeout=10):
        if not 1 <= attempts <= 60 or not all(
            math.isfinite(v) and 0 < v <= 30 for v in (interval, timeout)
        ):
            raise ReconcileError(
                "Retry and timeout parameters are outside their bounds"
            )
        if not token or any(c.isspace() for c in token):
            raise ReconcileError("Admin token must be a single nonempty bearer token")
        self.base = base
        self.token = token
        self.attempts = attempts
        self.interval = interval
        self.timeout = timeout
        self.opener = request.build_opener(request.ProxyHandler({}), NoRedirect())

    def call(self, method, path, body=None):
        headers = {
            "Authorization": "Bearer " + self.token,
            "Accept": "application/json",
        }
        payload = None
        if body is not None:
            headers["Content-Type"] = "application/json"
            payload = json.dumps(body, ensure_ascii=True).encode("utf-8")
        # Only reads are retried. A timed-out write may already have committed;
        # fail safely and allow an explicit idempotent rerun instead of replaying.
        attempts = self.attempts if method == "GET" else 1
        for attempt in range(attempts):
            try:
                req = request.Request(self.base + path, payload, headers, method=method)
                with self.opener.open(req, timeout=self.timeout) as response:
                    data = response.read(1048577)
                if len(data) > 1048576:
                    raise ReconcileError("Keycloak Admin API response exceeds limit")
                try:
                    return json.loads(data) if data else None
                except (ValueError, UnicodeError):
                    raise ReconcileError(
                        "Keycloak Admin API returned invalid JSON"
                    ) from None
            except error.HTTPError as exc:
                status = exc.code
                exc.close()
                if status not in (429, 502, 503, 504) or attempt == attempts - 1:
                    raise ApiError(status) from None
            except (
                error.URLError,
                TimeoutError,
                ConnectionError,
                OSError,
                http.client.HTTPException,
            ):
                if attempt == attempts - 1:
                    raise ReconcileError(
                        "Keycloak Admin API connection failed within retry bound"
                    ) from None
            time.sleep(self.interval)


def objects(value):
    if not isinstance(value, list) or not all(isinstance(item, dict) for item in value):
        raise ReconcileError("Keycloak Admin API returned an invalid object list")
    return value


def object_id(value):
    identifier = value.get("id")
    if not isinstance(identifier, str) or not identifier:
        raise ReconcileError("Keycloak Admin API object has no identifier")
    return parse.quote(identifier, safe="")


def same_setting(key, current, desired):
    # Keycloak represents URI collections as Java sets, so their JSON array
    # order is not stable. Do not rewrite an already-converged client for order.
    if key in ("redirectUris", "webOrigins"):
        return (
            isinstance(current, list)
            and all(isinstance(value, str) for value in current)
            and sorted(current) == sorted(desired)
        )
    return current == desired


def reconcile(
    api,
    origin,
    client_id,
    secret,
    *,
    client_name="CortenDesk",
    redirect_uris=None,
    reconcile_scopes=True,
    validate_only=False,
    include_logout_redirect=True,
):
    if not client_id or not secret:
        raise ReconcileError("Client identifier and secret must be nonempty")
    if redirect_uris is None:
        redirect_uris = [
            origin + "/login/oidc/callback",
            origin + "/login/oidc/client-callback",
        ]
    if not redirect_uris or not all(isinstance(uri, str) and uri for uri in redirect_uris):
        raise ReconcileError("At least one redirect URI is required")
    query = "/clients?" + parse.urlencode(
        {"clientId": client_id, "search": "false", "max": 2}
    )

    def find():
        matches = objects(api.call("GET", query))
        if (
            any(item.get("clientId") != client_id for item in matches)
            or len(matches) > 1
        ):
            raise ReconcileError(
                "Client lookup is ambiguous; refusing to modify any client"
            )
        return matches[0] if matches else None

    desired = {
        "clientId": client_id,
        "enabled": True,
        "protocol": "openid-connect",
        "clientAuthenticatorType": "client-secret",
        "publicClient": False,
        "bearerOnly": False,
        "standardFlowEnabled": True,
        "implicitFlowEnabled": False,
        "directAccessGrantsEnabled": False,
        "serviceAccountsEnabled": False,
        "fullScopeAllowed": False,
        "rootUrl": origin,
        "baseUrl": origin,
        "redirectUris": redirect_uris,
        "webOrigins": [origin],
    }
    if client_name is not None:
        desired["name"] = client_name
    attributes = {
        "pkce.code.challenge.method": "S256",
        "oauth2.device.authorization.grant.enabled": "false",
        "oidc.ciba.grant.enabled": "false",
    }
    if include_logout_redirect:
        attributes["post.logout.redirect.uris"] = origin + "/login"
    required_scopes = {}
    if reconcile_scopes:
        # openid is the OIDC protocol scope, not a realm client-scope object.
        # Resolve email/profile before mutating the client; never create scopes.
        scopes = objects(api.call("GET", "/client-scopes"))
        for name in ("email", "profile"):
            matches = [scope for scope in scopes if scope.get("name") == name]
            if len(matches) != 1 or matches[0].get("protocol") != "openid-connect":
                raise ReconcileError("Required OIDC realm scope is missing or ambiguous")
            required_scopes[name] = object_id(matches[0])
    client = find()
    if validate_only and client is None:
        raise ReconcileError("Client is missing; validation cannot create it")
    if client is None:
        try:
            create_body = {
                **desired,
                "secret": secret,
                "attributes": attributes,
            }
            if reconcile_scopes:
                create_body.update(
                    {
                        "defaultClientScopes": ["email", "profile"],
                        "optionalClientScopes": [],
                    }
                )
            api.call("POST", "/clients", create_body)
        except ApiError as exc:
            if exc.status != 409:
                raise
            # Another operator may have created it. Re-resolve, never trust a
            # Location header or take the first result of an ambiguous lookup.
        client = find()
        if client is None:
            raise ReconcileError("Client was not found after create")
    path = "/clients/" + object_id(client)
    current = api.call("GET", path)
    if not isinstance(current, dict) or current.get("clientId") != client_id:
        raise ReconcileError(
            "Client representation does not match requested identifier"
        )
    current_attributes = current.get("attributes") or {}
    if not isinstance(current_attributes, dict):
        raise ReconcileError("Client attributes are invalid")
    try:
        credential = api.call("GET", path + "/client-secret")
    except ApiError as exc:
        if exc.status != 404:
            raise
        credential = {"value": None}
    if not isinstance(credential, dict) or not isinstance(
        credential.get("value"), (str, type(None))
    ):
        raise ReconcileError("Cannot read existing client secret for reconciliation")
    changed = (
        any(
            not same_setting(key, current.get(key), value)
            for key, value in desired.items()
        )
        or any(
            current_attributes.get(key) != value for key, value in attributes.items()
        )
        or not hmac.compare_digest(
            (credential.get("value") or "").encode(), secret.encode()
        )
    )
    if changed:
        if validate_only:
            raise ReconcileError("Client configuration is not reconciled")
        # Minimal supported ClientRepresentation update, not a database write.
        api.call(
            "PUT",
            path,
            {
                **desired,
                "secret": secret,
                "attributes": {**current_attributes, **attributes},
            },
        )
    if reconcile_scopes:
        for kind in ("optional", "default"):
            scope_path = path + f"/{kind}-client-scopes"
            assigned = objects(api.call("GET", scope_path))
            target = set(required_scopes.values()) if kind == "default" else set()
            existing = {object_id(scope) for scope in assigned}
            if validate_only:
                if existing != target:
                    raise ReconcileError("Client scopes are not reconciled")
                continue
            for identifier in sorted(existing - target):
                api.call("DELETE", scope_path + "/" + identifier)
            for identifier in sorted(target - existing):
                api.call("PUT", scope_path + "/" + identifier)
            actual = {object_id(scope) for scope in objects(api.call("GET", scope_path))}
            if actual != target:
                raise ReconcileError("Keycloak did not retain the required client scopes")
    final = api.call("GET", path)
    if not isinstance(final, dict) or any(
        not same_setting(key, final.get(key), value) for key, value in desired.items()
    ):
        raise ReconcileError(
            "Keycloak did not retain the required client configuration"
        )
    final_attributes = final.get("attributes") or {}
    if not isinstance(final_attributes, dict) or any(
        final_attributes.get(key) != value for key, value in attributes.items()
    ):
        raise ReconcileError("Keycloak did not retain PKCE or logout configuration")
    final_secret = api.call("GET", path + "/client-secret")
    if (
        not isinstance(final_secret, dict)
        or not isinstance(final_secret.get("value"), str)
        or not hmac.compare_digest(final_secret["value"].encode(), secret.encode())
    ):
        raise ReconcileError("Keycloak did not retain the configured client secret")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--issuer", required=True)
    parser.add_argument("--origin", required=True)
    parser.add_argument("--client-id", default="cortendesk")
    parser.add_argument("--client-name", default="CortenDesk")
    parser.add_argument("--redirect-uri", action="append", dest="redirect_uris")
    parser.add_argument(
        "--preserve-client-scopes",
        action="store_true",
        help="Leave existing realm client-scope assignments unchanged",
    )
    parser.add_argument(
        "--validate-only",
        action="store_true",
        help="Read and validate the desired state without making writes",
    )
    parser.add_argument(
        "--omit-post-logout-redirect-uri",
        action="store_true",
        help="Do not manage the post-logout redirect attribute",
    )
    parser.add_argument("--client-secret-file", required=True)
    parser.add_argument("--admin-token-file", required=True)
    parser.add_argument("--attempts", type=int, default=12)
    parser.add_argument("--interval", type=float, default=1)
    parser.add_argument("--timeout", type=float, default=10)
    args = parser.parse_args(argv)
    try:
        base, origin = urls(args.issuer, args.origin)
        token = private_text(args.admin_token_file).rstrip("\r\n")
        secret = private_text(args.client_secret_file)
        api = AdminAPI(base, token, args.attempts, args.interval, args.timeout)
        reconcile(
            api,
            origin,
            args.client_id,
            secret,
            client_name=args.client_name,
            redirect_uris=args.redirect_uris,
            reconcile_scopes=not args.preserve_client_scopes,
            validate_only=args.validate_only,
            include_logout_redirect=not args.omit_post_logout_redirect_uri,
        )
    except (ReconcileError, ValueError):
        # Do not interpolate server errors, URLs, JSON, filenames or exception
        # details: a hostile server may echo the client secret or bearer token.
        print(
            "Keycloak client reconciliation failed; check access, readiness and client configuration",
            file=sys.stderr,
        )
        return 1
    print(
        "Keycloak client validated; real browser/native SSO login is not verified"
        if args.validate_only
        else "Keycloak client reconciled; real browser/native SSO login is not verified"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
