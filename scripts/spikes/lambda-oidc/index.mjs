// Lambda do spike do JWT authorizer: um emissor OIDC mínimo atrás do HTTP API.
// Rotas (caminho completo, nada reescreve o caminho):
//   GET /api/auth/.well-known/openid-configuration → { issuer, jwks_uri }
//   GET /api/auth/.well-known/jwks.json           → JWKS com a chave pública
//   GET /api/auth/token                           → JWT RS256 de teste (iss = issuer, aud = fiapx-api)
//   GET /api/privado                              → 200 (protegida pelo authorizer no gateway)
// A chave privada vem de PRIVATE_KEY_PEM (gerada pelo script a cada execução).
import { createHash, createPrivateKey, createPublicKey, randomUUID, sign } from "node:crypto";

const chavePrivada = createPrivateKey(process.env.PRIVATE_KEY_PEM);
const jwkPublico = createPublicKey(chavePrivada).export({ format: "jwk" });
const kid = createHash("sha256").update(JSON.stringify(jwkPublico)).digest("base64url").slice(0, 16);

const base64url = (objeto) => Buffer.from(JSON.stringify(objeto)).toString("base64url");
const json = (statusCode, corpo) => ({ statusCode, headers: { "content-type": "application/json" }, body: JSON.stringify(corpo) });

function emitirToken(issuer) {
  const agora = Math.floor(Date.now() / 1000);
  const cabecalho = base64url({ alg: "RS256", typ: "JWT", kid });
  const claims = base64url({ iss: issuer, aud: "fiapx-api", sub: randomUUID(), iat: agora, exp: agora + 3600 });
  const assinatura = sign("RSA-SHA256", Buffer.from(`${cabecalho}.${claims}`), chavePrivada).toString("base64url");
  return `${cabecalho}.${claims}.${assinatura}`;
}

export async function handler(evento) {
  const issuer = `https://${evento.requestContext.domainName}/api/auth`;
  switch (evento.rawPath) {
    case "/api/auth/.well-known/openid-configuration":
      return json(200, { issuer, jwks_uri: `${issuer}/.well-known/jwks.json` });
    case "/api/auth/.well-known/jwks.json":
      return json(200, { keys: [{ ...jwkPublico, kid, alg: "RS256", use: "sig" }] });
    case "/api/auth/token":
      return json(200, { accessToken: emitirToken(issuer), tokenType: "Bearer", expiresIn: 3600 });
    case "/api/privado":
      return json(200, { ok: true, sub: evento.requestContext.authorizer?.jwt?.claims?.sub ?? null });
    default:
      return json(404, { codigo: "NAO_ENCONTRADO" });
  }
}
