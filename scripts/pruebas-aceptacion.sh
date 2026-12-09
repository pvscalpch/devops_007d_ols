#!/usr/bin/env bash
# =====================================================================
# Pruebas de aceptacion de ms-auth-user
#
# Se ejecutan contra el servicio YA DESPLEGADO, no contra el codigo.
# Las pruebas unitarias y de integracion del pipeline verifican que el
# codigo es correcto; estas verifican que lo que quedo corriendo en el
# entorno responde como lo usaria un cliente real: registrarse, iniciar
# sesion y usar el token.
#
# Si cualquier verificacion falla, el script termina con codigo 1 y el
# job del pipeline queda en rojo.
#
# Uso:  scripts/pruebas-aceptacion.sh http://localhost:8090
# =====================================================================
set -euo pipefail

BASE_URL="${1:-http://localhost:8090}"

# Usuario unico por ejecucion: si el pipeline corre dos veces contra la
# misma base de datos, el registro no choca con el de la vez anterior.
USUARIO="aceptacion-$(date +%s)-$RANDOM"
CLAVE="Clave-Aceptacion-123"

FALLOS=0
TOTAL=0

ok()    { TOTAL=$((TOTAL + 1)); echo "  [OK]    $1"; }
falla() { TOTAL=$((TOTAL + 1)); FALLOS=$((FALLOS + 1)); echo "  [FALLA] $1"; }

# Devuelve el codigo HTTP y deja el cuerpo en /tmp/respuesta.json
pedir() {
  curl -s -o /tmp/respuesta.json -w '%{http_code}' "$@"
}

echo "Pruebas de aceptacion contra $BASE_URL"
echo

# --- 1. El servicio esta operativo -----------------------------------
CODIGO=$(pedir "$BASE_URL/api/health")
if [ "$CODIGO" = "200" ] && grep -q '"status":"UP"' /tmp/respuesta.json; then
  ok "GET /api/health responde 200 con status UP"
else
  falla "GET /api/health respondio $CODIGO: $(cat /tmp/respuesta.json)"
fi

# --- 2. Un usuario nuevo se puede registrar --------------------------
CODIGO=$(pedir -X POST "$BASE_URL/auth/register" \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"$USUARIO\",\"password\":\"$CLAVE\"}")
if [ "$CODIGO" = "200" ] || [ "$CODIGO" = "201" ]; then
  ok "POST /auth/register crea el usuario ($CODIGO)"
else
  falla "POST /auth/register respondio $CODIGO: $(cat /tmp/respuesta.json)"
fi

# --- 3. Con las credenciales correctas se obtiene un token -----------
CODIGO=$(pedir -X POST "$BASE_URL/auth/login" \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"$USUARIO\",\"password\":\"$CLAVE\"}")
TOKEN=$(sed -n 's/.*"accessToken":"\([^"]*\)".*/\1/p' /tmp/respuesta.json)
if [ "$CODIGO" = "200" ] && [ -n "$TOKEN" ]; then
  ok "POST /auth/login entrega un accessToken"
else
  falla "POST /auth/login respondio $CODIGO sin token: $(cat /tmp/respuesta.json)"
fi

# --- 4. Con una clave incorrecta NO se obtiene token -----------------
CODIGO=$(pedir -X POST "$BASE_URL/auth/login" \
  -H 'Content-Type: application/json' \
  -d "{\"username\":\"$USUARIO\",\"password\":\"clave-equivocada\"}")
if grep -q '"accessToken":"' /tmp/respuesta.json; then
  falla "POST /auth/login con clave incorrecta entrego un token ($CODIGO)"
else
  ok "POST /auth/login con clave incorrecta es rechazado ($CODIGO)"
fi

# --- 5. El token da acceso a un endpoint protegido -------------------
CODIGO=$(pedir "$BASE_URL/auth/me" -H "Authorization: Bearer $TOKEN")
if [ "$CODIGO" = "200" ] && grep -q "\"username\":\"$USUARIO\"" /tmp/respuesta.json; then
  ok "GET /auth/me con token devuelve al usuario correcto"
else
  falla "GET /auth/me con token respondio $CODIGO: $(cat /tmp/respuesta.json)"
fi

# --- 6. Sin token, el endpoint protegido se niega --------------------
CODIGO=$(pedir "$BASE_URL/auth/me")
if [ "$CODIGO" = "401" ] || [ "$CODIGO" = "403" ]; then
  ok "GET /auth/me sin token es rechazado ($CODIGO)"
else
  falla "GET /auth/me sin token respondio $CODIGO, se esperaba 401 o 403"
fi

# --- 7. Un usuario comun no puede ejecutar acciones de administrador -
CODIGO=$(pedir -X PUT "$BASE_URL/auth/promote/$USUARIO" -H "Authorization: Bearer $TOKEN")
if [ "$CODIGO" = "401" ] || [ "$CODIGO" = "403" ]; then
  ok "PUT /auth/promote con rol USER es rechazado ($CODIGO)"
else
  falla "PUT /auth/promote con rol USER respondio $CODIGO, se esperaba 403"
fi

echo
echo "Resultado: $((TOTAL - FALLOS)) de $TOTAL pruebas de aceptacion aprobadas"

if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  {
    echo "## Pruebas de aceptacion"
    echo "- Entorno: $BASE_URL"
    echo "- Aprobadas: $((TOTAL - FALLOS)) de $TOTAL"
  } >> "$GITHUB_STEP_SUMMARY"
fi

[ "$FALLOS" -eq 0 ]
