import { execFileSync } from "node:child_process";
import { timingSafeEqual } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";

export const name = "dsh-proxy-auth";
export const inject = [
  "connection",
  "connection.authentication",
  "sessionPersistence",
  "appReady",
];

export async function apply(ctx) {
  const secret = readFileSync(
    join(process.env.CREDENTIALS_DIRECTORY, "proxy-auth"),
    "utf8",
  );
  if (!/^[0-9a-f]{64}$/.test(secret)) {
    throw new Error(
      "DSH proxy credential must contain 64 lowercase hexadecimal characters",
    );
  }
  // SQLite otherwise opens lazily, potentially after accepting a browser login.
  await ctx.sessionPersistence.start();
  await ctx.sessionPersistence.list();
  const expected = Buffer.from(secret);
  const peer = ctx.connection.createPeer({ principal: { kind: "owner" } });
  ctx.connection.authentication.register({
    authenticate({ headers }) {
      const value =
        typeof headers.get === "function"
          ? headers.get("x-dsh-proxy-auth")
          : headers["x-dsh-proxy-auth"];
      if (typeof value !== "string" || value.length !== expected.length)
        return undefined;
      const actual = Buffer.from(value);
      if (
        actual.length === expected.length &&
        timingSafeEqual(actual, expected)
      )
        return peer;
      return undefined;
    },
  });
  ctx.provide("dshProxyReady", true);
  if (process.env.NOTIFY_SOCKET) {
    ctx.appReady.onReady(() => {
      if (!ctx.get("webApp")) throw new Error("DSH Web failed to start");
      execFileSync("systemd-notify", ["--ready"]);
    });
  }
}
