// Borda falsa para o teste do gateway/test/smoke.sh: imita o API Gateway + auth + video + web
// do jeito que o smoke espera. FALHA=<nome> liga um defeito para provar que o smoke o pega.
// Uso: node borda-falsa.mjs <porta>   (imprime "pronto" quando escuta)
import { createServer } from "node:http";
import { createSign, createVerify, generateKeyPairSync, randomUUID } from "node:crypto";

const porta = Number(process.argv[2]);
const falha = process.env.FALHA ?? "";
const base = `http://127.0.0.1:${porta}`;
const issuer = `${base}/api/auth`;
const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
const usuarios = new Map(); // email → { id, nome, senha }
const sessoes = new Map(); // cookie → token
let chamadasJwks = 0;

const b64url = (v) => Buffer.from(typeof v === "string" ? v : JSON.stringify(v)).toString("base64url");

function emitir(usuario) {
	const corpo = `${b64url({ alg: "RS256", typ: "JWT" })}.${b64url({ iss: issuer, aud: "fiapx-api", sub: usuario.id, email: usuario.email, nome: usuario.nome, exp: Math.floor(Date.now() / 1000) + 3600 })}`;
	const assinatura = createSign("RSA-SHA256").update(corpo).sign(privateKey).toString("base64url");
	return `${corpo}.${assinatura}`;
}

function validar(auth) {
	const token = (auth ?? "").replace(/^Bearer /, "");
	const [h, p, s] = token.split(".");
	if (!s) return null;
	const ok = createVerify("RSA-SHA256").update(`${h}.${p}`).verify(publicKey, Buffer.from(s, "base64url"));
	if (!ok && falha !== "aceita-token-forjado") return null;
	const claims = JSON.parse(Buffer.from(p, "base64url").toString());
	return claims.iss === issuer ? claims : null;
}

function json(res, status, corpo, extra = {}) {
	res.writeHead(status, { "content-type": "application/json; charset=utf-8", ...extra });
	res.end(corpo === undefined ? "" : JSON.stringify(corpo));
}

function ler(req) {
	return new Promise((ok) => {
		const partes = [];
		let tamanho = 0;
		req.on("data", (c) => {
			tamanho += c.length;
			if (tamanho <= 10 * 1024 * 1024) partes.push(c);
		});
		req.on("end", () => ok({ tamanho, texto: Buffer.concat(partes).toString("utf8") }));
	});
}

createServer(async (req, res) => {
	const url = new URL(req.url, base);
	const caminho = url.pathname;
	const corpo = await ler(req);

	// Limite de payload do HTTP API (10 MB).
	if (corpo.tamanho > 10 * 1024 * 1024 && falha !== "sem-413") return json(res, 413, { message: "Request Entity Too Large" });

	// Só do teste: quantos usuários sobraram (o smoke precisa apagar o dele mesmo falhando).
	if (caminho === "/__usuarios") return json(res, 200, { total: usuarios.size });

	if (caminho === "/metrics" || caminho.startsWith("/mailpit")) {
		if (falha === "metrics-exposto") return res.writeHead(200, { "content-type": "text/plain" }).end("fiapx_x 1");
		return json(res, 404, { message: "Not Found" });
	}

	if (caminho === "/api/auth/.well-known/openid-configuration") {
		return json(res, 200, { issuer: falha === "issuer-errado" ? "https://outro/api/auth" : issuer, jwks_uri: `${issuer}/.well-known/jwks.json` });
	}
	if (caminho === "/api/auth/.well-known/jwks.json") {
		if (falha === "jwks-fora") return json(res, 503, { message: "Service Unavailable" });
		// Borda recém-criada: as 2 primeiras chamadas ainda falham.
		if (falha === "jwks-demora" && ++chamadasJwks <= 2) return json(res, 503, { message: "Service Unavailable" });
		return json(res, 200, { keys: [{ ...publicKey.export({ format: "jwk" }), alg: "RS256", use: "sig", kid: "teste" }] });
	}
	if (caminho === "/api/auth/cadastro" && req.method === "POST") {
		const { nome, email, senha } = JSON.parse(corpo.texto);
		if (nome !== "Smoke Ação") return json(res, 400, { codigo: "DADOS_INVALIDOS", mensagem: `nome chegou como ${nome}` });
		if (usuarios.has(email)) return json(res, 409, { codigo: "EMAIL_JA_CADASTRADO" });
		const usuario = { id: randomUUID(), nome, email, senha };
		usuarios.set(email, usuario);
		return json(res, 201, { id: usuario.id, nome, email });
	}
	if (caminho === "/api/auth/login" && req.method === "POST") {
		const { email, senha } = JSON.parse(corpo.texto);
		const usuario = usuarios.get(email);
		if (!usuario || usuario.senha !== senha) return json(res, 401, { codigo: "CREDENCIAIS_INVALIDAS" });
		return json(res, 200, { accessToken: emitir(usuario), tokenType: "Bearer", expiresIn: 3600 });
	}
	if (caminho === "/api/auth/me" && req.method === "DELETE") {
		const claims = validar(req.headers.authorization);
		if (!claims) return json(res, 401, { message: "Unauthorized" });
		usuarios.delete(claims.email);
		res.writeHead(204).end();
		return;
	}
	if (caminho === "/api/videos" || caminho === "/api/videos/") {
		if (falha === "videos-sem-auth" && caminho === "/api/videos/") return json(res, 200, { itens: [], pagina: 1, tamanho: 20, total: 0 });
		if (!validar(req.headers.authorization)) return json(res, 401, { message: "Unauthorized" });
		return json(res, 200, { itens: [], pagina: 1, tamanho: 20, total: 0 });
	}
	if (caminho === "/bff/auth/entrar" && req.method === "POST") {
		const { email, senha } = JSON.parse(corpo.texto);
		const usuario = usuarios.get(email);
		if (!usuario || usuario.senha !== senha) return json(res, 401, { codigo: "CREDENCIAIS_INVALIDAS" });
		const cookie = randomUUID();
		sessoes.set(cookie, emitir(usuario));
		res.writeHead(204, { "set-cookie": `fiapx_sessao=${cookie}; Path=/; HttpOnly; SameSite=Lax` }).end();
		return;
	}
	if (caminho === "/bff/videos") {
		const cookie = /fiapx_sessao=([^;]+)/.exec(req.headers.cookie ?? "")?.[1];
		if (!cookie || !sessoes.has(cookie)) return json(res, 401, { codigo: "NAO_AUTENTICADO" });
		return json(res, 200, { itens: [], pagina: 1, tamanho: 20, total: 0 });
	}
	if (caminho === "/videos") {
		if (falha === "videos-vira-api") return json(res, 401, { message: "Unauthorized" });
		res.writeHead(302, { location: "/entrar?voltar=/videos", "content-type": "text/html" }).end("<html></html>");
		return;
	}
	json(res, 404, { message: "Not Found" });
}).listen(porta, "127.0.0.1", () => console.log("pronto"));
