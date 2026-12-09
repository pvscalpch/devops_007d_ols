#!/usr/bin/env bash
# =====================================================================
# Despliegue de ms-auth-user y su monitoreo en Kubernetes
#
# Es el mismo script que ejecuta el job deploy-k8s del pipeline, y
# sirve igual contra un cluster local (kind, minikube, Docker Desktop).
# Que el pipeline y una persona desplieguen con los mismos pasos es lo
# que hace el despliegue reproducible.
#
# Uso:
#   scripts/desplegar-k8s.sh ghcr.io/pvscalpch/ms-auth-user:sha-<commit>
#
# Las credenciales se leen de las variables MYSQL_ROOT_PASSWORD,
# JWT_SECRET y GRAFANA_ADMIN_PASSWORD. Si no existen, se generan al
# azar: en un entorno efimero nadie necesita conocerlas.
#
# No aplica k8s/04-httproute.yaml ni la carpeta istio/: ambos requieren
# Istio instalado en el cluster. Dentro del cluster se accede con
# "kubectl port-forward" (ver monitoring/README.md).
# =====================================================================
set -euo pipefail

IMAGEN="${1:?Indica la imagen a desplegar, por ejemplo ghcr.io/pvscalpch/ms-auth-user:sha-<commit>}"
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
NS=ms-auth-user
NS_MON=monitoreo

azar() { openssl rand -hex 24; }
MYSQL_ROOT_PASSWORD="${MYSQL_ROOT_PASSWORD:-$(azar)}"
JWT_SECRET="${JWT_SECRET:-$(azar)}"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:-$(azar)}"

# "create --dry-run=client -o yaml | apply" en vez de "create": asi el
# script se puede ejecutar dos veces sin fallar porque el recurso ya
# existe. Es la forma de que un paso imperativo sea idempotente.
aplicar_secret() {
  kubectl create secret generic "$@" --dry-run=client -o yaml | kubectl apply -f -
}
aplicar_configmap() {
  kubectl create configmap "$@" --dry-run=client -o yaml | kubectl apply -f -
}

echo "==> 1. Namespace de la aplicacion"
kubectl apply -f "$RAIZ/k8s/00-namespace.yaml"

echo "==> 2. Credenciales (Secret creado en el cluster, nunca desde Git)"
aplicar_secret ms-auth-user-secrets -n "$NS" \
  --from-literal=mysql-root-password="$MYSQL_ROOT_PASSWORD" \
  --from-literal=jwt-secret="$JWT_SECRET"

echo "==> 3. Base de datos"
kubectl apply -f "$RAIZ/k8s/02-mysql.yaml"
kubectl rollout status deployment/mysql -n "$NS" --timeout=300s

echo "==> 4. Microservicio con la imagen $IMAGEN"
# El manifiesto versionado declara una etiqueta fija; aqui se reemplaza
# por la del commit que se esta desplegando, sin modificar el archivo.
sed "s|image: ghcr.io/pvscalpch/ms-auth-user:.*|image: $IMAGEN|" \
  "$RAIZ/k8s/03-ms-auth-user.yaml" | kubectl apply -f -
kubectl rollout status deployment/ms-auth-user -n "$NS" --timeout=420s

echo "==> 5. Autoescalado horizontal"
kubectl apply -f "$RAIZ/k8s/05-hpa.yaml"

echo "==> 6. Prometheus"
kubectl apply -f "$RAIZ/monitoring/k8s/prometheus.yaml"
aplicar_configmap prometheus-config -n "$NS_MON" \
  --from-file=prometheus.yml="$RAIZ/monitoring/prometheus/prometheus-k8s.yml" \
  --from-file=alertas.yml="$RAIZ/monitoring/prometheus/alertas.yml"
# Si la configuracion cambio, Prometheus debe releerla
kubectl rollout restart deployment/prometheus -n "$NS_MON" >/dev/null
kubectl rollout status deployment/prometheus -n "$NS_MON" --timeout=180s

echo "==> 7. Grafana con el dashboard versionado"
aplicar_secret grafana-admin -n "$NS_MON" --from-literal=password="$GRAFANA_ADMIN_PASSWORD"
aplicar_configmap grafana-datasources -n "$NS_MON" \
  --from-file="$RAIZ/monitoring/grafana/provisioning/datasources/prometheus.yml"
aplicar_configmap grafana-proveedores -n "$NS_MON" \
  --from-file="$RAIZ/monitoring/grafana/provisioning/dashboards/dashboards.yml"
aplicar_configmap grafana-dashboards -n "$NS_MON" \
  --from-file="$RAIZ/monitoring/grafana/dashboards/ms-auth-user.json"
kubectl apply -f "$RAIZ/monitoring/k8s/grafana.yaml"
kubectl rollout restart deployment/grafana -n "$NS_MON" >/dev/null
kubectl rollout status deployment/grafana -n "$NS_MON" --timeout=180s

echo
echo "Despliegue completo:"
kubectl get deployments,pods,hpa -n "$NS" -o wide
kubectl get deployments,pods -n "$NS_MON"
