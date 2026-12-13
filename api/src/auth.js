// Validates the Microsoft Entra ID access token sent by the front end.
import { createRemoteJWKSet, jwtVerify } from "jose";

const tenantId = process.env.ENTRA_TENANT_ID;
const clientId = process.env.ENTRA_CLIENT_ID;

const jwks = createRemoteJWKSet(
  new URL(`https://login.microsoftonline.com/${tenantId}/discovery/v2.0/keys`)
);

export class AuthError extends Error {}

/** Returns { userId, name } for a valid token, or throws AuthError. */
export async function requireUser(request) {
  const header = request.headers.get("authorization") || "";
  const match = header.match(/^Bearer (.+)$/i);
  if (!match) throw new AuthError("Missing bearer token");

  try {
    const { payload } = await jwtVerify(match[1], jwks, {
      issuer: `https://login.microsoftonline.com/${tenantId}/v2.0`,
      audience: clientId,
    });
    if (!String(payload.scp || "").split(" ").includes("access_as_user")) {
      throw new AuthError("Token is missing the access_as_user scope");
    }
    return { userId: payload.oid, name: payload.name || payload.preferred_username };
  } catch (err) {
    if (err instanceof AuthError) throw err;
    throw new AuthError(`Invalid token: ${err.code || err.message}`);
  }
}
