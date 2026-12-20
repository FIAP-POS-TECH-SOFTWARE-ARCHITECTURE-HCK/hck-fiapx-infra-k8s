#!/usr/bin/env python3
"""Valida sem cluster o dashboard e os alertas da spec 12. Uso: python test/validar-observabilidade.py"""
import json, re, sys
from pathlib import Path

raiz = Path(__file__).resolve().parent.parent / "observabilidade"
erros = []

def checar(cond, msg):
    if not cond:
        erros.append(msg)

# --- dashboard ---
d = json.loads((raiz / "dashboards" / "processamento-videos.json").read_text(encoding="utf8"))
checar(d.get("uid"), "dashboard sem uid estável")
checar(d.get("title") == "Processamento de vídeos", "título do dashboard")
vars_ = {v["name"] for v in d["templating"]["list"]}
checar({"datasource", "namespace"} <= vars_, "variáveis datasource e namespace")
paineis = d["panels"]
checar(len(paineis) == 9, f"esperava 9 painéis, achei {len(paineis)}")
for p in paineis:
    t = p.get("title", "?")
    checar(p.get("title"), f"painel {p.get('id')} sem título")
    checar(p["fieldConfig"]["defaults"].get("unit"), f"{t}: sem unidade")
    checar(p["datasource"]["uid"] == "${datasource}", f"{t}: datasource fixo")
    checar(p["targets"], f"{t}: sem queries")
    for a in p["targets"]:
        checar(a["datasource"]["uid"] == "${datasource}", f"{t}: datasource da query fixo")
        checar('namespace="$namespace"' in a["expr"], f"{t}: query sem $namespace")
        checar(a["expr"].count("(") == a["expr"].count(")") and a["expr"].count("{") == a["expr"].count("}"), f"{t}: parênteses/chaves desbalanceados")
        checar("sum(fiapx_fila" not in a["expr"] and not re.search(r"sum by \([^)]*\) \(fiapx_fila_mensagens", a["expr"]), f"{t}: fila com sum")
        checar("usuarioId" not in a["expr"] and "videoId" not in a["expr"], f"{t}: label de alta cardinalidade")
checar(len({p["id"] for p in paineis}) == 9, "ids de painel repetidos")

# --- alertas (estrutural; promtool, se existir, complementa: ver README) ---
import yaml  # PyYAML
r = yaml.safe_load((raiz / "alertas.yaml").read_text(encoding="utf8"))
checar(r["kind"] == "PrometheusRule", "kind")
regras = {x["alert"]: x for g in r["spec"]["groups"] for x in g["rules"]}
checar(set(regras) == {"FiapxDlqComMensagens", "FiapxTaxaFalhaAlta", "FiapxFilaParada", "FiapxProcessorSemReplica"}, f"alertas: {sorted(regras)}")
for n, x in regras.items():
    checar(x["labels"]["severidade"] in ("aviso", "critico"), f"{n}: severidade")
    checar(x["annotations"].get("summary") and x["annotations"].get("description"), f"{n}: sem descrição")
    checar(x.get("for"), f"{n}: sem for")
    e = x["expr"]
    checar(e.count("(") == e.count(")") and e.count("{") == e.count("}"), f"{n}: expr desbalanceada")
    if "fiapx_fila_mensagens" in e:
        checar(re.search(r"max by \([^)]*\) \(fiapx_fila_mensagens", e) is not None, f"{n}: fila deve usar max by")
        checar("sum" not in re.sub(r"sum by \(namespace\) \(increase", "", e), f"{n}: sum sobre fila")
def exige(n, trechos, para):
    checar(regras[n].get("for") == para, f"{n}: for deve ser {para}, é {regras[n].get('for')}")
    e = regras[n]["expr"]
    for t in trechos:
        checar(t in e, f"{n}: expr sem {t!r}")

exige("FiapxDlqComMensagens", ['fila=~".*-dlq"', 'tipo="visiveis"', "> 0"], "1m")
exige("FiapxTaxaFalhaAlta", ["increase(", "[10m]", "> 0.2", ">= 5", 'resultado="FALHA_PERMANENTE"'], "1m")
checar("[5m]" not in regras["FiapxTaxaFalhaAlta"]["expr"], "TaxaFalhaAlta: janela deve ser só 10m")
exige("FiapxFilaParada", ['fila="processamento"', "increase(", "[5m]", "unless on (namespace)", "fiapx_processamento_em_andamento"], "2m")
exige("FiapxProcessorSemReplica", ['namespace="prod"', "kube_deployment_status_replicas", "== 0", "> 0"], "3m")
checar(regras["FiapxDlqComMensagens"]["labels"]["severidade"] == "critico" and regras["FiapxTaxaFalhaAlta"]["labels"]["severidade"] == "aviso", "severidades da spec")
# promtool (binário ou docker), se existir
import shutil, subprocess, tempfile, os
cmd = None
if shutil.which("promtool"):
    cmd = ["promtool"]
elif shutil.which("docker") and subprocess.run(["docker", "info"], capture_output=True).returncode == 0:
    cmd = ["docker"]
if cmd is None:
    print("AVISO: promtool/docker indisponível, pulando promtool check rules")
else:
    with tempfile.TemporaryDirectory() as tmp:
        arq = os.path.join(tmp, "regras.yml")
        with open(arq, "w", encoding="utf8", newline="\n") as f:
            yaml.safe_dump(r["spec"], f, allow_unicode=True)
        if cmd == ["promtool"]:
            c = ["promtool", "check", "rules", arq]
        else:
            c = ["docker", "run", "--rm", "-v", f"{tmp}:/r", "--entrypoint", "promtool", "prom/prometheus", "check", "rules", "/r/regras.yml"]
        env = dict(os.environ, MSYS_NO_PATHCONV="1")
        res = subprocess.run(c, capture_output=True, text=True, env=env)
        checar(res.returncode == 0, "promtool check rules: " + (res.stdout + res.stderr)[-300:])
# o chart local precisa entregar o arquivo sem interpretar {{ }}
tpl = (raiz / "templates" / "alertas.yaml").read_text(encoding="utf8")
checar('.Files.Get "alertas.yaml"' in tpl, "template do chart")

if erros:
    print("FALHOU:\n- " + "\n- ".join(erros)); sys.exit(1)
print(f"OK: {len(paineis)} painéis, {len(regras)} alertas")
