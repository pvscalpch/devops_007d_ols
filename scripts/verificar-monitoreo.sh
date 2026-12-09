#!/usr/bin/env bash
# =====================================================================
# Verificacion del monitoreo desplegado en Kubernetes
#
# No basta con que los pods de Prometheus y Grafana esten "Running":
# este script comprueba que el monitoreo realmente funciona.
#
#   1. Prometheus encontro a TODAS las replicas de ms-auth-user y las
#      esta leyendo (objetivo "up").
#   2. Ya tiene metricas de trafico HTTP de la aplicacion.
#   3. Cargo las reglas de alerta de monitoring/prometheus/alertas.yml.
#   4. Grafana tiene el dashboard cargado y su datasource responde.
#
# Uso: scripts/verificar-monitoreo.sh   (con kubectl apuntando al cluster)
# =====================================================================
set -euo pipefail

NS=ms-auth-user
NS_MON=monitoreo
PROM=http://localhost:9090
GRAF=http://localhost:3000
FALLOS=0

ok()    { echo "  [OK]    $1"; }
falla() { FALLOS=$((FALLOS + 1)); echo "  [FALLA] $1"; }

kubectl port-forward -n "$NS_MON" svc/prometheus 9090:9090 >/dev/null 2>&1 &
PF1=$!
kubectl port-forward -n "$NS_MON" svc/grafana 3000:3000 >/dev/null 2>&1 &
PF2=$!
trap 'kill $PF1 $PF2 2>/dev/null || true' EXIT
sleep 5

consulta() {
  curl -fsS --get "$PROM/api/v1/query" --data-urlencode "query=$1" \
    | python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(int(float(r[0]["value"][1])) if r else 0)'
}

REPLICAS=$(kubectl get deployment ms-auth-user -n "$NS" -o jsonpath='{.status.readyReplicas}')
echo "Replicas listas de ms-auth-user: $REPLICAS"
echo

# Prometheus raspa cada 15 s: se espera hasta 2 minutos a que vea todo
OBJETIVOS=0
for _ in $(seq 1 24); do
  OBJETIVOS=$(consulta 'count(up{job="ms-auth-user"} == 1)' || echo 0)
  [ "$OBJETIVOS" -ge "$REPLICAS" ] && break
  sleep 5
done
if [ "$OBJETIVOS" -ge "$REPLICAS" ]; then
  ok "Prometheus lee las $OBJETIVOS replicas de ms-auth-user"
else
  falla "Prometheus lee $OBJETIVOS de $REPLICAS replicas"
fi

SERIES=0
for _ in $(seq 1 12); do
  SERIES=$(consulta 'count(http_server_requests_seconds_count{job="ms-auth-user"})' || echo 0)
  [ "$SERIES" -gt 0 ] && break
  sleep 5
done
if [ "$SERIES" -gt 0 ]; then
  ok "Hay $SERIES series de trafico HTTP de la aplicacion"
else
  falla "Prometheus no tiene metricas http_server_requests de la aplicacion"
fi

REGLAS=$(curl -fsS "$PROM/api/v1/rules" \
  | python3 -c 'import json,sys; g=json.load(sys.stdin)["data"]["groups"]; print(sum(len(x["rules"]) for x in g))')
if [ "$REGLAS" -gt 0 ]; then
  ok "Prometheus cargo $REGLAS reglas de alerta"
else
  falla "Prometheus no cargo reglas de alerta"
fi

if curl -fsS "$GRAF/api/search?query=ms-auth-user" | grep -q '"uid":"ms-auth-user"'; then
  ok "Grafana tiene cargado el dashboard ms-auth-user"
else
  falla "Grafana no tiene el dashboard ms-auth-user"
fi

if curl -fsS "$GRAF/api/datasources/proxy/uid/prometheus/api/v1/query?query=up" | grep -q '"status":"success"'; then
  ok "El datasource de Grafana consulta a Prometheus"
else
  falla "El datasource de Grafana no logra consultar a Prometheus"
fi

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## Monitoreo en Kubernetes"
    echo "| Verificacion | Resultado |"
    echo "|---|---|"
    echo "| Replicas leidas por Prometheus | $OBJETIVOS de $REPLICAS |"
    echo "| Series de trafico HTTP | $SERIES |"
    echo "| Reglas de alerta cargadas | $REGLAS |"
    echo "| Fallos | $FALLOS |"
  } >> "$GITHUB_STEP_SUMMARY"
fi

[ "$FALLOS" -eq 0 ]
