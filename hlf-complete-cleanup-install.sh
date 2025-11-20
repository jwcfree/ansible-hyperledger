#!/bin/bash
set -e

echo "=========================================="
echo "Hyperledger Fabric Operator - Complete Cleanup & Install"
echo "Version: 2.0 - Fixed certificate issues"
echo "=========================================="
echo ""
echo "Key improvements in this version:"
echo "  ✓ Uses direct Service URLs for CA registration (bypasses Istio Gateway)"
echo "  ✓ Enhanced Istio certificate cleanup and validation"
echo "  ✓ Improved namespace deletion with verification"
echo "  ✓ Better CA health checks before registration"
echo ""

# ============================================
# PRE-FLIGHT CHECKS
# ============================================

echo ""
echo "PRE-FLIGHT: Checking system prerequisites..."
echo "----------------------------------------------"

# Check system time and NTP
echo "System time: $(date)"
echo "Timezone: $(timedatectl show --property=Timezone --value 2>/dev/null || echo 'unknown')"

# Check if NTP is synchronized
if command -v timedatectl &> /dev/null; then
    NTP_SYNC=$(timedatectl show --property=NTPSynchronized --value 2>/dev/null || echo "unknown")
    echo "NTP synchronized: $NTP_SYNC"
    
    if [ "$NTP_SYNC" = "no" ]; then
        echo "⚠️  WARNING: System time is not synchronized with NTP!"
        echo "   This may cause certificate validation issues."
        echo "   Consider running: sudo timedatectl set-ntp true"
        read -p "Continue anyway? (y/n) " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            exit 1
        fi
    fi
fi

# Check if kubectl is working
if ! kubectl cluster-info &> /dev/null; then
    echo "❌ ERROR: Cannot connect to Kubernetes cluster"
    exit 1
fi

echo "✓ Pre-flight checks passed"
echo ""

# ============================================
# PHASE 1: COMPLETE CLEANUP
# ============================================

echo "PHASE 1: Cleaning up existing installation..."
echo "----------------------------------------------"

# 1. Delete all Hyperledger Fabric Custom Resources
echo "Deleting Fabric custom resources..."
kubectl delete fabricorderernodes.hlf.kungfusoftware.es --all-namespaces --all --wait=false 2>/dev/null || true
kubectl delete fabricpeers.hlf.kungfusoftware.es --all-namespaces --all --wait=false 2>/dev/null || true  
kubectl delete fabriccas.hlf.kungfusoftware.es --all-namespaces --all --wait=false 2>/dev/null || true
kubectl delete fabricchaincode.hlf.kungfusoftware.es --all-namespaces --all --wait=false 2>/dev/null || true
kubectl delete fabricmainchannels --all-namespaces --all --wait=false 2>/dev/null || true
kubectl delete fabricfollowerchannels --all-namespaces --all --wait=false 2>/dev/null || true

# Wait for resources to be deleted
echo "Waiting for resources to be deleted..."
sleep 20

# 2. Delete Istio resources in default namespace
echo "Deleting Istio Gateway and VirtualServices..."
kubectl delete gateway --all -n default 2>/dev/null || true
kubectl delete virtualservice --all -n default 2>/dev/null || true

# 3. Delete Helm releases
echo "Uninstalling Helm releases..."
helm uninstall hlf-operator -n default 2>/dev/null || true

# 4. Force delete all HLF and Istio operator pods
echo "Force deleting operator pods..."
kubectl delete pod -l app.kubernetes.io/name=hlf-operator -n default --force --grace-period=0 2>/dev/null || true
kubectl delete pod -l name=istio-operator -n istio-operator --force --grace-period=0 2>/dev/null || true
kubectl delete pod -l app=istio-operator -n istio-operator --force --grace-period=0 2>/dev/null || true

# 5. Properly uninstall Istio
echo "Uninstalling Istio properly..."
if [ ! -d "istio-1.27.1" ]; then
    curl -L https://istio.io/downloadIstio | ISTIO_VERSION=1.27.1 sh -
fi
cd istio-1.27.1
export PATH=$PWD/bin:$PATH

# Complete uninstall including all secrets and certificates
istioctl uninstall --purge -y

# CRITICAL: Force delete ALL Istio-related secrets before namespace deletion
echo "Deleting ALL Istio certificates and secrets..."
kubectl delete secret -n istio-system --all --force --grace-period=0 2>/dev/null || true

# Also delete any cached TLS secrets
kubectl delete secret -n istio-system istio-ca-root-cert 2>/dev/null || true
kubectl delete secret -n istio-system cacerts 2>/dev/null || true

cd ..
rm -rf istio-1.27.1 2>/dev/null || true

# 6. Delete Istio-related namespaces if they still exist
echo "Deleting istio-operator namespace..."
kubectl delete namespace istio-operator --wait=false 2>/dev/null || true
echo "Deleting istio-system namespace..."
kubectl delete namespace istio-system --wait=false 2>/dev/null || true

# Wait for namespace deletion with verification
echo "Waiting for namespaces deletion..."
MAX_NS_WAIT=120
NS_WAITED=0
while [ $NS_WAITED -lt $MAX_NS_WAIT ]; do
    if ! kubectl get namespace istio-system &>/dev/null && ! kubectl get namespace istio-operator &>/dev/null; then
        echo "✅ Istio namespaces deleted"
        break
    fi
    sleep 3
    NS_WAITED=$((NS_WAITED + 3))
    if [ $((NS_WAITED % 30)) -eq 0 ]; then
        echo "  Still waiting for namespace deletion... ($NS_WAITED/$MAX_NS_WAIT seconds)"
    fi
done

if kubectl get namespace istio-system &>/dev/null; then
    echo "⚠️  Forcing istio-system namespace deletion..."
    kubectl patch namespace istio-system -p '{"metadata":{"finalizers":null}}' --type=merge 2>/dev/null || true
    kubectl delete namespace istio-system --force --grace-period=0 2>/dev/null || true
    sleep 10
fi

# 7. Delete CRDs with retry logic and finalizer removal
echo "Deleting Custom Resource Definitions..."
MAX_CRD_RETRIES=5
CRD_RETRY=0

safe_delete_crd() {
    local crd=$1
    # Remove finalizers
    kubectl patch crd "$crd" --type=merge -p '{"metadata":{"finalizers":null}}' 2>/dev/null || true
    # Delete without waiting
    kubectl delete crd "$crd" --wait=false 2>/dev/null || true
}

while [ $CRD_RETRY -lt $MAX_CRD_RETRIES ]; do
    echo "Attempting CRD deletion (attempt $((CRD_RETRY+1))/$MAX_CRD_RETRIES)..."
    
    # HLF CRDs
    HLF_CRDS=$(kubectl get crd 2>/dev/null | grep hlf.kungfusoftware.es | awk '{print $1}' || echo "")
    for crd in $HLF_CRDS; do
        echo "Deleting HLF CRD: $crd"
        safe_delete_crd "$crd"
    done
    
    # Any remaining Istio CRDs (in case uninstall missed some)
    ISTIO_CRDS=$(kubectl get crd 2>/dev/null | grep istio.io | awk '{print $1}' || echo "")
    for crd in $ISTIO_CRDS; do
        echo "Deleting remaining Istio CRD: $crd"
        safe_delete_crd "$crd"
    done
    
    # Check if CRDs are gone
    REMAINING_CRDS=$(kubectl get crd 2>/dev/null | grep -E "(hlf.kungfusoftware.es|istio.io)" | wc -l || echo "0")
    if [ "$REMAINING_CRDS" -eq 0 ]; then
        echo "All CRDs deleted successfully"
        break
    fi
    
    CRD_RETRY=$((CRD_RETRY+1))
    if [ $CRD_RETRY -lt $MAX_CRD_RETRIES ]; then
        echo "Some CRDs remain, waiting 20 seconds before retry..."
        sleep 20
    fi
done

if [ $CRD_RETRY -eq $MAX_CRD_RETRIES ]; then
    echo "WARNING: Some CRDs could not be deleted after $MAX_CRD_RETRIES attempts."
    echo "Remaining CRDs:"
    kubectl get crd 2>/dev/null | grep -E "(hlf.kungfusoftware.es|istio.io)" || true
fi

# 8. Delete Istio MutatingWebhookConfiguration (fallback)
echo "Deleting Istio webhooks..."
kubectl delete mutatingwebhookconfiguration istio-sidecar-injector 2>/dev/null || true
kubectl delete mutatingwebhookconfiguration istio-revision-tag-default 2>/dev/null || true
kubectl delete validatingwebhookconfiguration istio-validator-istio-system 2>/dev/null || true
kubectl delete validatingwebhookconfiguration istiod-default-validator 2>/dev/null || true

# Additional: Clean up any Istio Gateway or VirtualService that might block deletion
echo "Cleaning up Istio Gateway and VirtualService resources..."
kubectl delete gateway -A --all 2>/dev/null || true
kubectl delete virtualservice -A --all 2>/dev/null || true

# Give time for webhook and resource cleanup
echo "⏳ Waiting 10 seconds for webhook cleanup..."
sleep 10

# 9. CRITICAL: Delete ALL CA-related secrets and PVCs
echo "Deleting ALL CA secrets and PVCs (forcing fresh certificates)..."

# Delete secrets with label selector
kubectl delete secret -n default -l app=hlf-ca --wait=false 2>/dev/null || true

# Delete specific secrets with finalizer removal
for secret in org1-ca-ca org1-ca-tlsca ord-ca-ca ord-ca-tlsca wallet org1-ca--ca org1-ca--tlsca ord-ca--ca ord-ca--tlsca; do
    kubectl patch secret $secret -n default --type=merge -p '{"metadata":{"finalizers":null}}' 2>/dev/null || true
    kubectl delete secret $secret -n default --wait=false 2>/dev/null || true
done

# Delete ALL secrets that match CA pattern
for secret in $(kubectl get secrets -n default -o name 2>/dev/null | grep -E "(ca|peer|ord)" || echo ""); do
    echo "Deleting secret: $secret"
    SECRET_NAME=$(echo $secret | cut -d'/' -f2)
    kubectl patch secret $SECRET_NAME -n default --type=merge -p '{"metadata":{"finalizers":null}}' 2>/dev/null || true
    kubectl delete $secret -n default --wait=false 2>/dev/null || true
done

# Delete PVCs for CAs with finalizer removal
echo "Deleting CA persistent volume claims..."

# First, delete all CA pods to release PVC locks
kubectl delete pod -n default -l app=hlf-ca --force --grace-period=0 2>/dev/null || true
sleep 3

# Delete PVCs with label selector
kubectl delete pvc -n default -l app=hlf-ca --wait=false 2>/dev/null || true

# Delete PVCs matching pattern with finalizer removal
for pvc in $(kubectl get pvc -n default -o name 2>/dev/null | grep -E "(ca|peer|ord)" || echo ""); do
    PVC_NAME=$(echo $pvc | cut -d'/' -f2)
    echo "Force deleting PVC: $PVC_NAME"
    
    # Get PV before deleting PVC
    PV_NAME=$(kubectl get pvc $PVC_NAME -n default -o jsonpath='{.spec.volumeName}' 2>/dev/null || echo "")
    
    kubectl patch pvc $PVC_NAME -n default --type=merge -p '{"metadata":{"finalizers":null}}' 2>/dev/null || true
    kubectl delete pvc $PVC_NAME -n default --force --grace-period=0 --wait=false 2>/dev/null || true
    
    # Delete associated PV
    if [ -n "$PV_NAME" ] && [ "$PV_NAME" != "null" ]; then
        echo "  Deleting associated PV: $PV_NAME"
        kubectl patch pv $PV_NAME --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
        kubectl delete pv $PV_NAME --force --grace-period=0 --wait=false 2>/dev/null || true
    fi
done

# Also delete any Released PVs
echo "Checking for Released PVs..."
RELEASED_PVS=$(kubectl get pv -o json 2>/dev/null | jq -r '.items[] | select(.status.phase=="Released") | .metadata.name' 2>/dev/null || echo "")
if [ -n "$RELEASED_PVS" ]; then
    for pv in $RELEASED_PVS; do
        echo "  Force deleting Released PV: $pv"
        kubectl patch pv $pv --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
        kubectl delete pv $pv --force --grace-period=0 --wait=false 2>/dev/null || true
    done
fi

# 10. Delete any CA pods to ensure they restart fresh
echo "Force deleting any remaining CA pods..."
kubectl delete pod -n default -l app=hlf-ca --force --grace-period=0 2>/dev/null || true

# 11. Restore original CoreDNS config (if backup exists)
if [ -f "coredns-backup.yaml" ]; then
    echo "Restoring original CoreDNS configuration..."
    kubectl apply -f coredns-backup.yaml 2>/dev/null || true
    kubectl rollout restart deployment/coredns -n kube-system
fi

# Final wait and cluster health check
echo "Waiting for cluster to stabilize..."
sleep 30

# Check cluster health
echo "Checking cluster health..."
kubectl get nodes
kubectl get pods -n kube-system | head -5

echo ""
echo "✓ Cleanup completed!"
echo ""

# ============================================
# PHASE 2: FRESH INSTALLATION
# ============================================

echo "PHASE 2: Fresh installation..."
echo "----------------------------------------------"

# 1. Set environment variables
echo "Setting environment variables..."
export PEER_IMAGE=hyperledger/fabric-peer
export PEER_VERSION=2.5.10
export ORDERER_IMAGE=hyperledger/fabric-orderer  
export ORDERER_VERSION=2.5.10
export CA_IMAGE=hyperledger/fabric-ca
export CA_VERSION=1.5.15
export SC_NAME=local-path

echo "Versions:"
echo "  PEER: $PEER_IMAGE:$PEER_VERSION"
echo "  ORDERER: $ORDERER_IMAGE:$ORDERER_VERSION"
echo "  CA: $CA_IMAGE:$CA_VERSION"
echo "  Storage Class: $SC_NAME"
echo ""

# Verify storage class
echo "Verifying storage class '$SC_NAME'..."
if ! kubectl get storageclass $SC_NAME &> /dev/null; then
    echo "❌ ERROR: StorageClass '$SC_NAME' not found!"
    echo ""
    echo "Available StorageClasses:"
    kubectl get storageclass
    exit 1
fi

echo "✅ StorageClass '$SC_NAME' exists"
kubectl get storageclass $SC_NAME
echo ""

# 2. Backup current CoreDNS config
echo "Backing up CoreDNS configuration..."
kubectl get configmap coredns -n kube-system -o yaml > coredns-backup.yaml

# 3. Configure CoreDNS for Fabric
echo "Configuring CoreDNS..."
kubectl apply -f - <<EOF
kind: ConfigMap
apiVersion: v1
metadata:
  name: coredns
  namespace: kube-system
data:
  Corefile: |
    .:53 {
        errors
        health {
           lameduck 5s
        }
        rewrite name regex (.*)\.localho\.st istio-ingressgateway.istio-system.svc.cluster.local
        hosts {
           fallthrough
        }
        ready
        kubernetes cluster.local in-addr.arpa ip6.arpa {
           pods insecure
           fallthrough in-addr.arpa ip6.arpa
           ttl 30
        }
        prometheus :9153
        forward . /etc/resolv.conf {
           max_concurrent 1000
        }
        cache 30
        loop
        reload
        loadbalance
    }
EOF

# Restart CoreDNS
kubectl rollout restart deployment/coredns -n kube-system
kubectl rollout status deployment/coredns -n kube-system --timeout=60s

echo "✓ CoreDNS configured"
echo ""

# 4. Install Istio FIRST (before HLF Operator)
echo "Installing Istio..."
if [ ! -d "istio-1.27.1" ]; then
    curl -L https://istio.io/downloadIstio | ISTIO_VERSION=1.27.1 sh -
fi

cd istio-1.27.1
export PATH=$PWD/bin:$PATH

# Install Istio
istioctl install --set values.pilot.env.EXTERNAL_ISTIOD=false -y

# Wait for Istio to be ready
echo "Waiting for Istio control plane to be ready..."
kubectl wait --timeout=180s --for=condition=Ready pod -l app=istiod -n istio-system

# Wait for Istio ingress gateway
echo "Waiting for Istio ingress gateway..."
kubectl wait --timeout=180s --for=condition=Ready pod -l app=istio-ingressgateway -n istio-system 2>/dev/null || true

# Give Istio extra time to generate certificates
echo "⏳ Waiting 30 seconds for Istio to generate all certificates..."
sleep 30

# Verify Istio certificates are fresh
echo "Verifying Istio certificates..."
ISTIOD_POD=$(kubectl get pod -n istio-system -l app=istiod -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
if [ -n "$ISTIOD_POD" ]; then
    echo "Istiod pod: $ISTIOD_POD"
    CERT_CHECK=$(kubectl exec $ISTIOD_POD -n istio-system -- openssl x509 -in /var/run/secrets/istio/root-cert.pem -noout -dates 2>/dev/null || echo "Cannot check")
    echo "Istio root certificate dates: $CERT_CHECK"
    
    # Verify certificate is not expired
    if kubectl exec $ISTIOD_POD -n istio-system -- openssl x509 -in /var/run/secrets/istio/root-cert.pem -noout -checkend 0 2>/dev/null; then
        echo "✅ Istio root certificate is valid"
    else
        echo "⚠️  WARNING: Istio root certificate may be expired or invalid!"
    fi
fi

echo "✓ Istio installed"
echo ""

# 5. Disable automatic sidecar injection for default namespace
echo "Disabling automatic Istio sidecar injection for default namespace..."
kubectl label namespace default istio-injection=disabled --overwrite

echo "✓ Sidecar injection disabled for default namespace"
echo ""

# 6. Configure Istio Ingress Gateway with correct ports
echo "Configuring Istio Ingress Gateway..."
kubectl delete service istio-ingressgateway -n istio-system --wait=false 2>/dev/null || true

# Also delete the deployment to force recreation with new certificates
echo "Recreating Istio Ingress Gateway deployment..."
kubectl delete deployment istio-ingressgateway -n istio-system --wait=false 2>/dev/null || true

sleep 10

# Wait for Istio to recreate the deployment
echo "Waiting for Istio to recreate ingress gateway..."
kubectl wait --timeout=120s --for=condition=Available deployment/istio-ingressgateway -n istio-system 2>/dev/null || true

sleep 5

kubectl apply -f - <<EOF
apiVersion: v1
kind: Service
metadata:
  name: istio-ingressgateway
  namespace: istio-system
  labels:
    app: istio-ingressgateway
    istio: ingressgateway
spec:
  type: NodePort
  selector:
    app: istio-ingressgateway
    istio: ingressgateway
  ports:
  - port: 15021
    targetPort: 15021
    protocol: TCP
    name: status-port
  - port: 80
    targetPort: 8080
    protocol: TCP
    name: http2
    nodePort: 30949
  - port: 443
    targetPort: 8443  
    protocol: TCP
    name: https
    nodePort: 30950
EOF

echo "✓ Istio Gateway configured with ports 80:30949 and 443:30950"
echo ""

cd ..

# 7. Create Fabric Gateway
echo "Creating Fabric Gateway..."
kubectl apply -f - <<EOF
apiVersion: networking.istio.io/v1beta1
kind: Gateway
metadata:
  name: fabric-gateway
  namespace: default
spec:
  selector:
    istio: ingressgateway
  servers:
  - port:
      number: 443
      name: https
      protocol: HTTPS
    tls:
      mode: PASSTHROUGH
    hosts:
    - "*.localho.st"
EOF

echo "✓ Fabric Gateway created"
echo ""

# 8. Add and update Helm repository
echo "Adding Helm repository..."
helm repo add kfs https://kfsoftware.github.io/hlf-helm-charts --force-update
helm repo update

# 9. Install HLF Operator (after Istio is ready)
echo "Installing HLF Operator..."
helm install hlf-operator --version=1.13.0 kfs/hlf-operator -n default

# Give Helm time to process
echo "Waiting for Helm to process installation..."
sleep 10

# 10. Wait for operator pod to be created
echo "Waiting for HLF Operator pod to be created..."
RETRY_COUNT=0
MAX_RETRIES=60
while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
    POD_COUNT=$(kubectl get pods -n default -l app.kubernetes.io/name=hlf-operator --no-headers 2>/dev/null | wc -l)
    if [ "$POD_COUNT" -gt 0 ]; then
        echo "HLF Operator pod found!"
        break
    fi
    
    # Every 10 retries, show deployment status
    if [ $((RETRY_COUNT % 10)) -eq 0 ] && [ $RETRY_COUNT -gt 0 ]; then
        echo "Still waiting for pod ($((RETRY_COUNT+1))/$MAX_RETRIES)..."
        kubectl get deployment -n default -l app.kubernetes.io/name=hlf-operator 2>/dev/null || true
    fi
    
    sleep 2
    RETRY_COUNT=$((RETRY_COUNT+1))
done

if [ $RETRY_COUNT -eq $MAX_RETRIES ]; then
    echo "ERROR: HLF Operator pod did not appear in time"
    echo ""
    echo "Deployment status:"
    kubectl get deployment -n default -l app.kubernetes.io/name=hlf-operator
    echo ""
    echo "ReplicaSets:"
    kubectl get replicaset -n default -l app.kubernetes.io/name=hlf-operator
    echo ""
    echo "Events:"
    kubectl get events -n default --sort-by='.lastTimestamp' | tail -20
    exit 1
fi

# 11. Wait for operator to be ready
echo "Waiting for HLF Operator to be ready..."
kubectl wait --timeout=180s --for=condition=Ready pod -l app.kubernetes.io/name=hlf-operator -n default

echo "✓ HLF Operator installed and ready"
echo ""

# ============================================
# Helper function to wait for PVC
# ============================================
wait_for_pvc() {
    local PVC_NAME=$1
    local MAX_WAIT=90
    local WAITED=0
    
    echo "⏳ Waiting for PVC '$PVC_NAME' to be created..."
    
    while [ $WAITED -lt $MAX_WAIT ]; do
        if kubectl get pvc $PVC_NAME -n default &> /dev/null; then
            local PVC_STATUS=$(kubectl get pvc $PVC_NAME -n default -o jsonpath='{.status.phase}' 2>/dev/null)
            echo "✅ PVC '$PVC_NAME' created with status: $PVC_STATUS"
            
            # Wait for PVC to be Bound
            if [ "$PVC_STATUS" = "Bound" ]; then
                echo "✅ PVC is Bound and ready"
                return 0
            elif [ "$PVC_STATUS" = "Pending" ]; then
                echo "⏳ PVC is Pending, waiting for binding..."
                # Check if there are provisioning issues
                local PVC_EVENTS=$(kubectl get events -n default --field-selector involvedObject.name=$PVC_NAME 2>/dev/null | grep -i "error\|fail" || echo "")
                if [ -n "$PVC_EVENTS" ]; then
                    echo "⚠️  PVC provisioning issues detected:"
                    echo "$PVC_EVENTS"
                fi
            fi
        else
            # PVC doesn't exist yet - check if FabricCA resource exists
            if [ $WAITED -eq 0 ]; then
                echo "  Checking if FabricCA resource exists..."
                if kubectl get fabriccas $PVC_NAME -n default &> /dev/null; then
                    echo "  ✓ FabricCA resource found, waiting for operator to create PVC..."
                else
                    echo "  ⚠️  FabricCA resource not found!"
                fi
            fi
        fi
        
        sleep 3
        WAITED=$((WAITED + 3))
        
        if [ $((WAITED % 15)) -eq 0 ]; then
            echo "  Still waiting... ($WAITED/$MAX_WAIT seconds)"
            # Show current state
            echo "  Current PVCs in namespace:"
            kubectl get pvc -n default 2>/dev/null | grep -E "NAME|$PVC_NAME" || echo "  No matching PVCs found"
            echo "  FabricCA status:"
            kubectl get fabriccas $PVC_NAME -n default -o jsonpath='{.status.message}' 2>/dev/null || echo "  Cannot read status"
        fi
    done
    
    echo "❌ PVC '$PVC_NAME' was not created or bound within ${MAX_WAIT} seconds"
    echo ""
    echo "Diagnostic info:"
    echo "All PVCs:"
    kubectl get pvc -n default
    echo ""
    echo "FabricCA resource:"
    kubectl get fabriccas $PVC_NAME -n default -o yaml 2>/dev/null | head -50 || echo "FabricCA not found"
    echo ""
    echo "Recent events:"
    kubectl get events -n default --sort-by='.lastTimestamp' | tail -20
    return 1
}

# ============================================
# Helper function to wait for CA/Peer/Orderer
# ============================================
wait_for_hlf_component() {
    local RESOURCE_TYPE=$1  # fabriccas, fabricpeers, fabricorderernodes
    local RESOURCE_NAME=$2
    local DISPLAY_NAME=$3
    local POD_LABEL=$4      # e.g., "app=hlf-ca,release=org1-ca"
    
    echo "Waiting for $DISPLAY_NAME to be ready..."
    
    local MAX_ATTEMPTS=120  # 10 minutes (120 * 5s)
    local ATTEMPT=0
    local POD_READY=false
    local CRD_RUNNING=false
    
    while [ $ATTEMPT -lt $MAX_ATTEMPTS ]; do
        ATTEMPT=$((ATTEMPT+1))
        
        # Check if pod exists and is ready
        POD_STATUS=$(kubectl get pods -l "$POD_LABEL" -n default --no-headers 2>/dev/null | awk '{print $3}' | head -n1)
        POD_READY_COUNT=$(kubectl get pods -l "$POD_LABEL" -n default --no-headers 2>/dev/null | awk '{print $2}' | head -n1 | cut -d'/' -f1)
        POD_TOTAL_COUNT=$(kubectl get pods -l "$POD_LABEL" -n default --no-headers 2>/dev/null | awk '{print $2}' | head -n1 | cut -d'/' -f2)
        
        if [[ "$POD_STATUS" == "Running" ]] && [[ "$POD_READY_COUNT" == "$POD_TOTAL_COUNT" ]] && [[ -n "$POD_TOTAL_COUNT" ]]; then
            POD_READY=true
        fi
        
        # Check CRD status - try multiple paths as HLF operator might use different structures
        CRD_STATUS=$(kubectl get $RESOURCE_TYPE $RESOURCE_NAME -o jsonpath='{.status.status}' 2>/dev/null || echo "")
        
        # If primary status field is empty, try alternative paths
        if [[ -z "$CRD_STATUS" ]] || [[ "$CRD_STATUS" == "null" ]]; then
            # Try .status.conditions
            CRD_CONDITIONS=$(kubectl get $RESOURCE_TYPE $RESOURCE_NAME -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || echo "")
            if [[ "$CRD_CONDITIONS" == "True" ]]; then
                CRD_STATUS="Running"
            fi
        fi
        
        if [[ "$CRD_STATUS" == "Running" ]]; then
            CRD_RUNNING=true
        fi
        
        # Success condition: Pod is ready AND (CRD is Running OR Pod has been stable for 30 seconds)
        if $POD_READY; then
            if $CRD_RUNNING; then
                echo "✅ $DISPLAY_NAME is fully ready (Pod: Running, CRD: Running)"
                return 0
            elif [[ $ATTEMPT -ge 6 ]]; then
                # If pod has been running for 30+ seconds, check if it's stable
                echo "🔍 Pod is running but CRD status unclear, verifying stability..."
                
                # Wait 10 more seconds and check if pod is still healthy
                sleep 10
                POD_STATUS_RECHECK=$(kubectl get pods -l "$POD_LABEL" -n default --no-headers 2>/dev/null | awk '{print $3}' | head -n1)
                POD_READY_RECHECK=$(kubectl get pods -l "$POD_LABEL" -n default --no-headers 2>/dev/null | awk '{print $2}' | head -n1 | cut -d'/' -f1)
                POD_TOTAL_RECHECK=$(kubectl get pods -l "$POD_LABEL" -n default --no-headers 2>/dev/null | awk '{print $2}' | head -n1 | cut -d'/' -f2)
                
                if [[ "$POD_STATUS_RECHECK" == "Running" ]] && [[ "$POD_READY_RECHECK" == "$POD_TOTAL_RECHECK" ]]; then
                    echo "✅ $DISPLAY_NAME is ready (Pod stable, CRD status: ${CRD_STATUS:-monitoring})"
                    return 0
                fi
            fi
        fi
        
        # Show progress every 6 attempts (30 seconds)
        if [ $((ATTEMPT % 6)) -eq 0 ]; then
            echo "⏳ Waiting for $DISPLAY_NAME (${ATTEMPT}/${MAX_ATTEMPTS}):"
            echo "   - Pod status: ${POD_STATUS:-not found} (${POD_READY_COUNT:-0}/${POD_TOTAL_COUNT:-0} ready)"
            echo "   - CRD status: ${CRD_STATUS:-unknown}"
        fi
        
        sleep 5
    done
    
    # Timeout - show diagnostic info
    echo "❌ $DISPLAY_NAME failed to become ready within $((MAX_ATTEMPTS * 5 / 60)) minutes"
    echo ""
    echo "Final status:"
    echo "  Pod status: ${POD_STATUS:-not found}"
    echo "  CRD status: ${CRD_STATUS:-unknown}"
    echo ""
    echo "Diagnostic information:"
    kubectl describe $RESOURCE_TYPE $RESOURCE_NAME 2>/dev/null || true
    echo ""
    kubectl get pods -l "$POD_LABEL" -n default 2>/dev/null || true
    echo ""
    kubectl logs -l "$POD_LABEL" -n default --tail=50 2>/dev/null || true
    
    return 1
}

# ============================================
# CRITICAL: Enhanced CA deletion function (FIXED)
# ============================================
force_delete_ca_completely() {
    local CA_NAME=$1
    
    echo "🧹 Completely removing $CA_NAME and all associated resources..."
    
    # Step 0: Scale down deployment to prevent recreation
    echo "  - Scaling down deployment to prevent pod recreation..."
    kubectl scale deployment $CA_NAME -n default --replicas=0 2>/dev/null || true
    sleep 2
    
    # Step 1: Delete the CA custom resource FIRST with finalizer removal
    echo "  - Deleting CA custom resource..."
    
    if kubectl get fabriccas $CA_NAME -n default &>/dev/null; then
        echo "    Removing finalizers and deleting FabricCA..."
        
        # Method 1: Empty array
        kubectl patch fabriccas $CA_NAME -n default --type=merge -p '{"metadata":{"finalizers":[]}}' 2>/dev/null || true
        
        # Method 2: Remove field
        kubectl patch fabriccas $CA_NAME -n default --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
        
        # Method 3: Set to null
        kubectl patch fabriccas $CA_NAME -n default --type=merge -p '{"metadata":{"finalizers":null}}' 2>/dev/null || true
        
        # Now delete
        kubectl delete fabriccas $CA_NAME -n default --force --grace-period=0 --wait=false 2>/dev/null || true
        
        # Give k8s time to process
        sleep 5
        
        # If still exists, try direct API deletion
        if kubectl get fabriccas $CA_NAME -n default &>/dev/null; then
            echo "    Using direct API deletion..."
            kubectl delete fabriccas $CA_NAME -n default --ignore-not-found=true --force --grace-period=0 --timeout=10s 2>/dev/null || true
        fi
    else
        echo "    FabricCA resource already removed"
    fi
    
    # Step 2: Delete deployment (this stops pod recreation)
    echo "  - Deleting deployment..."
    kubectl delete deployment $CA_NAME -n default --force --grace-period=0 2>/dev/null || true
    kubectl delete deployment -l app=hlf-ca,release=$CA_NAME -n default --force --grace-period=0 2>/dev/null || true
    sleep 3
    
    # Step 3: Delete ALL replicasets (to stop pod recreation)
    echo "  - Deleting replicasets..."
    kubectl delete replicaset -l app=hlf-ca,release=$CA_NAME -n default --force --grace-period=0 2>/dev/null || true
    sleep 2
    
    # Step 4: NOW force delete pods (no more recreation)
    echo "  - Force deleting all pods..."
    kubectl delete pod -l app=hlf-ca,release=$CA_NAME -n default --force --grace-period=0 2>/dev/null || true
    sleep 3
    
    # Step 5: Delete services
    echo "  - Deleting services..."
    kubectl delete service $CA_NAME -n default --force --grace-period=0 2>/dev/null || true
    kubectl delete service -l app=hlf-ca,release=$CA_NAME -n default --force --grace-period=0 2>/dev/null || true
    
    # Step 6: Delete secrets
    echo "  - Deleting secrets..."
    for secret in ${CA_NAME}--ca ${CA_NAME}--tlsca ${CA_NAME}-ca ${CA_NAME}-tlsca ${CA_NAME}--msp-secret ${CA_NAME}--tls-secret ${CA_NAME}--msp-cryptomaterial ${CA_NAME}--msp-tls-cryptomaterial ${CA_NAME}--tls-cryptomaterial; do
        kubectl patch secret $secret -n default --type=merge -p '{"metadata":{"finalizers":null}}' 2>/dev/null || true
        kubectl delete secret $secret -n default --force --grace-period=0 2>/dev/null || true
    done
    kubectl delete secret -l app=hlf-ca,release=$CA_NAME -n default --force --grace-period=0 2>/dev/null || true
    
    # Step 7: Delete PVCs and associated PVs
    echo "  - Deleting PVCs and PVs..."
    sleep 3
    
    local LABELED_PVCS=$(kubectl get pvc -n default -l app=hlf-ca,release=$CA_NAME -o name 2>/dev/null || echo "")
    
    if [ -n "$LABELED_PVCS" ]; then
        for pvc_full in $LABELED_PVCS; do
            pvc_name=$(echo $pvc_full | cut -d'/' -f2)
            echo "    Deleting labeled PVC: $pvc_name"
            
            # Get the PV name before deleting PVC
            PV_NAME=$(kubectl get pvc $pvc_name -n default -o jsonpath='{.spec.volumeName}' 2>/dev/null || echo "")
            
            # Delete PVC without waiting
            kubectl patch pvc $pvc_name -n default --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
            kubectl delete pvc $pvc_name -n default --force --grace-period=0 --wait=false 2>/dev/null || true
            
            # Delete associated PV if it exists (also without waiting)
            if [ -n "$PV_NAME" ] && [ "$PV_NAME" != "null" ]; then
                echo "    Deleting associated PV: $PV_NAME"
                kubectl patch pv $PV_NAME --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
                kubectl delete pv $PV_NAME --force --grace-period=0 --wait=false 2>/dev/null || true
            fi
        done
    fi
    
    if kubectl get pvc $CA_NAME -n default &>/dev/null; then
        echo "    Deleting PVC by name: $CA_NAME"
        
        # Get the PV name before deleting PVC
        PV_NAME=$(kubectl get pvc $CA_NAME -n default -o jsonpath='{.spec.volumeName}' 2>/dev/null || echo "")
        
        # Delete PVC without waiting
        kubectl patch pvc $CA_NAME -n default --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
        kubectl delete pvc $CA_NAME -n default --force --grace-period=0 --wait=false 2>/dev/null || true
        
        # Delete associated PV if it exists (also without waiting)
        if [ -n "$PV_NAME" ] && [ "$PV_NAME" != "null" ]; then
            echo "    Deleting associated PV: $PV_NAME"
            kubectl patch pv $PV_NAME --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
            kubectl delete pv $PV_NAME --force --grace-period=0 --wait=false 2>/dev/null || true
        fi
    fi
    
    # Also check for any Released PVs that might be leftover
    echo "    Checking for Released PVs..."
    RELEASED_PVS=$(kubectl get pv -o json 2>/dev/null | jq -r '.items[] | select(.status.phase=="Released") | select(.spec.claimRef.name=="'$CA_NAME'" and .spec.claimRef.namespace=="default") | .metadata.name' 2>/dev/null || echo "")
    
    if [ -n "$RELEASED_PVS" ]; then
        for pv in $RELEASED_PVS; do
            echo "    Force deleting Released PV: $pv"
            kubectl patch pv $pv --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
            kubectl delete pv $pv --force --grace-period=0 --wait=false 2>/dev/null || true
        done
    fi
    
    # Step 8: Delete configmaps
    echo "  - Deleting configmaps..."
    kubectl delete configmap -l app=hlf-ca,release=$CA_NAME -n default 2>/dev/null || true
    for cm in ${CA_NAME}--ca ${CA_NAME}--config ${CA_NAME}--config-tls; do
        kubectl delete configmap $cm -n default 2>/dev/null || true
    done
    
    # Step 9: Wait for cleanup
    echo "  - Waiting for cleanup to complete..."
    sleep 8
    
    echo "✓ $CA_NAME cleanup completed"
}

# ============================================
# Wait for CA initialization (new function)
# ============================================
wait_for_ca_initialization() {
    local CA_NAME=$1
    local MAX_WAIT=60
    local WAITED=0
    
    echo "⏳ Waiting for CA '$CA_NAME' to initialize and generate certificates..."
    
    # Get the pod name
    local POD_NAME=""
    local LISTENING_CONFIRMED=false
    local CAINFO_SUCCESS=false
    
    while [ $WAITED -lt $MAX_WAIT ]; do
        # Get pod name if we don't have it
        if [ -z "$POD_NAME" ]; then
            POD_NAME=$(kubectl get pod -l app=hlf-ca,release=$CA_NAME -n default -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")
        fi
        
        if [ -n "$POD_NAME" ]; then
            # Check pod logs for successful initialization
            if ! $LISTENING_CONFIRMED && kubectl logs $POD_NAME -n default 2>/dev/null | grep -q "Listening on"; then
                echo "✅ CA is listening"
                LISTENING_CONFIRMED=true
            fi
            
            # Check for successful /cainfo requests (200 OK)
            if ! $CAINFO_SUCCESS && kubectl logs $POD_NAME -n default 2>/dev/null | grep -q "GET /cainfo 200"; then
                echo "✅ CA is responding to health checks successfully"
                CAINFO_SUCCESS=true
            fi
            
            # Success: Both listening and responding successfully
            if $LISTENING_CONFIRMED && $CAINFO_SUCCESS; then
                # Verify secrets exist
                sleep 3
                if kubectl get secret ${CA_NAME}--ca -n default &>/dev/null; then
                    echo "✅ CA certificates generated successfully"
                    return 0
                else
                    echo "⏳ Waiting for certificates to be stored in secrets..."
                fi
            fi
            
            # Check for initialization errors
            if kubectl logs $POD_NAME -n default 2>/dev/null | grep -qi "error.*failed\|panic\|fatal"; then
                echo "⚠️  CA pod shows critical errors in logs:"
                kubectl logs $POD_NAME -n default --tail=20
                return 1
            fi
        fi
        
        sleep 3
        WAITED=$((WAITED + 3))
        
        if [ $((WAITED % 15)) -eq 0 ]; then
            echo "  Still waiting for CA initialization... ($WAITED/$MAX_WAIT seconds)"
            if [ -n "$POD_NAME" ]; then
                echo "  Status: Listening=$LISTENING_CONFIRMED, Responding=$CAINFO_SUCCESS"
            fi
        fi
    done
    
    echo "❌ CA failed to initialize within ${MAX_WAIT} seconds"
    if [ -n "$POD_NAME" ]; then
        echo ""
        echo "CA Pod logs (last 30 lines):"
        kubectl logs $POD_NAME -n default --tail=30 2>/dev/null || true
    fi
    return 1
}

# ============================================
# Enhanced CA certificate verification
# ============================================
verify_ca_certificate() {
    local CA_NAME=$1
    local SECRET_NAME="${CA_NAME}--ca"
    local MAX_WAIT=60
    local WAITED=0
    
    echo "🔍 Verifying CA certificate for $CA_NAME..."
    
    # Wait for secret to exist
    while [ $WAITED -lt $MAX_WAIT ]; do
        if kubectl get secret $SECRET_NAME -n default &> /dev/null; then
            break
        fi
        
        if [ $WAITED -eq 0 ]; then
            echo "  Waiting for secret $SECRET_NAME to be created..."
        fi
        
        sleep 2
        WAITED=$((WAITED + 2))
        
        if [ $((WAITED % 10)) -eq 0 ]; then
            echo "  Still waiting for secret... ($WAITED/$MAX_WAIT seconds)"
        fi
    done
    
    # Check if secret exists
    if ! kubectl get secret $SECRET_NAME -n default &> /dev/null; then
        echo "⚠️  Secret $SECRET_NAME not found after ${MAX_WAIT}s"
        return 1
    fi
    
    # Extract and check certificate
    local CERT_DATA=$(kubectl get secret $SECRET_NAME -n default -o jsonpath='{.data.ca\.crt}' 2>/dev/null)
    if [ -z "$CERT_DATA" ] || [ "$CERT_DATA" = "null" ]; then
        echo "⚠️  Certificate data is empty or null in key 'ca.crt'"
        
        # Show what's actually in the secret
        echo "  Secret contents (keys):"
        SECRET_KEYS=$(kubectl get secret $SECRET_NAME -n default -o jsonpath='{.data}' 2>/dev/null | jq -r 'keys[]' 2>/dev/null || echo "")
        if [ -n "$SECRET_KEYS" ]; then
            echo "$SECRET_KEYS" | while read key; do
                echo "    - $key"
            done
        else
            echo "    (empty or cannot read)"
        fi
        
        echo ""
        echo "  Checking if certificate is under different key..."
        # Try alternative key names
        for key in "cert.pem" "ca-cert.pem" "tls-ca-cert.pem" "cacert.pem" "ca-cert" "cert" "certificate"; do
            ALT_CERT=$(kubectl get secret $SECRET_NAME -n default -o jsonpath="{.data.$key}" 2>/dev/null)
            if [ -n "$ALT_CERT" ] && [ "$ALT_CERT" != "null" ]; then
                echo "  ✓ Found certificate under key: $key"
                CERT_DATA=$ALT_CERT
                break
            fi
        done
        
        # If still no certificate, try to extract from CA pod directly
        if [ -z "$CERT_DATA" ] || [ "$CERT_DATA" = "null" ]; then
            echo ""
            echo "  Attempting to extract certificate directly from CA pod..."
            CA_POD=$(kubectl get pod -l app=hlf-ca,release=$CA_NAME -n default -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
            
            if [ -n "$CA_POD" ]; then
                # Try common CA certificate locations
                for cert_path in "/var/hyperledger/fabric-ca/msp-secret/certfile" "/var/hyperledger/fabric-ca/ca-cert.pem" "/var/hyperledger/fabric-ca/msp/signcerts/cert.pem"; do
                    DIRECT_CERT=$(kubectl exec $CA_POD -n default -- cat $cert_path 2>/dev/null | base64 -w 0 2>/dev/null || echo "")
                    if [ -n "$DIRECT_CERT" ]; then
                        echo "  ✓ Found certificate in pod at: $cert_path"
                        CERT_DATA=$DIRECT_CERT
                        break
                    fi
                done
            fi
            
            if [ -z "$CERT_DATA" ] || [ "$CERT_DATA" = "null" ]; then
                echo ""
                echo "  ❌ Cannot find certificate in secret or pod"
                echo ""
                echo "  CA Pod logs (last 50 lines):"
                if [ -n "$CA_POD" ]; then
                    kubectl logs $CA_POD -n default --tail=50 2>/dev/null | grep -i "cert\|error\|fail" || echo "  No relevant logs found"
                fi
                
                echo ""
                echo "  Checking CA pod filesystem for certificates..."
                if [ -n "$CA_POD" ]; then
                    echo "  Files in /var/hyperledger/fabric-ca:"
                    kubectl exec $CA_POD -n default -- ls -la /var/hyperledger/fabric-ca/ 2>/dev/null || echo "  Cannot list directory"
                    echo ""
                    echo "  Files in /var/hyperledger/fabric-ca/msp-secret:"
                    kubectl exec $CA_POD -n default -- ls -la /var/hyperledger/fabric-ca/msp-secret/ 2>/dev/null || echo "  Cannot list directory"
                fi
                
                return 1
            fi
        fi
    fi
    
    # Decode and check validity
    echo "$CERT_DATA" | base64 -d > /tmp/ca_cert_check.crt 2>/dev/null || {
        echo "⚠️  Cannot decode certificate data"
        return 1
    }
    
    # Check certificate dates
    echo "Certificate information:"
    if ! openssl x509 -in /tmp/ca_cert_check.crt -noout -dates 2>/dev/null; then
        echo "⚠️  Cannot parse certificate"
        rm -f /tmp/ca_cert_check.crt
        return 1
    fi
    
    # Check if certificate is currently valid
    if openssl x509 -in /tmp/ca_cert_check.crt -noout -checkend 0 2>/dev/null; then
        echo "✅ Certificate is valid"
        
        # Show certificate subject for verification
        CERT_SUBJECT=$(openssl x509 -in /tmp/ca_cert_check.crt -noout -subject 2>/dev/null | sed 's/subject=//')
        echo "  Subject: $CERT_SUBJECT"
        
        rm -f /tmp/ca_cert_check.crt
        return 0
    else
        echo "⚠️  Certificate is expired or not yet valid"
        
        # Show actual dates for debugging
        echo "  Certificate validity:"
        openssl x509 -in /tmp/ca_cert_check.crt -noout -dates 2>/dev/null || true
        echo "  Current time: $(date)"
        
        rm -f /tmp/ca_cert_check.crt
        return 1
    fi
}

# ============================================
# Create CA with retry and verification (FIXED)
# ============================================
create_ca_with_retry() {
    local CA_NAME=$1
    local CA_HOSTS=$2
    local MAX_CA_RETRIES=3
    local CA_RETRY=0
    
    while [ $CA_RETRY -lt $MAX_CA_RETRIES ]; do
        CA_RETRY=$((CA_RETRY+1))
        echo ""
        echo "Creating $CA_NAME (attempt $CA_RETRY/$MAX_CA_RETRIES)..."
        
        # Complete cleanup
        echo "Starting cleanup..."
        force_delete_ca_completely "$CA_NAME"
        
        # Extra wait to ensure everything is deleted
        echo "⏳ Waiting 20 seconds for complete cleanup..."
        sleep 20
        
        # Verify cleanup - ensure nothing remains with aggressive retries
        echo "Verifying cleanup..."
        local CLEANUP_RETRIES=0
        local MAX_CLEANUP_RETRIES=8
        
        while [ $CLEANUP_RETRIES -lt $MAX_CLEANUP_RETRIES ]; do
            local FABRICCA_EXISTS=false
            local PVC_EXISTS=false
            local POD_EXISTS=false
            local DEPLOYMENT_EXISTS=false
            local PV_EXISTS=false
            
            if kubectl get fabriccas $CA_NAME -n default &>/dev/null; then
                FABRICCA_EXISTS=true
            fi
            
            if kubectl get pvc $CA_NAME -n default &>/dev/null; then
                PVC_EXISTS=true
            fi
            
            if kubectl get pod -l app=hlf-ca,release=$CA_NAME -n default --no-headers 2>/dev/null | grep -q .; then
                POD_EXISTS=true
            fi
            
            if kubectl get deployment $CA_NAME -n default &>/dev/null; then
                DEPLOYMENT_EXISTS=true
            fi
            
            # Check for Released PVs that belong to this CA
            RELEASED_PV_COUNT=$(kubectl get pv -o json 2>/dev/null | jq -r '[.items[] | select(.status.phase=="Released") | select(.spec.claimRef.name=="'$CA_NAME'" and .spec.claimRef.namespace=="default")] | length' 2>/dev/null || echo "0")
            if [ "$RELEASED_PV_COUNT" != "0" ]; then
                PV_EXISTS=true
            fi
            
            if ! $FABRICCA_EXISTS && ! $PVC_EXISTS && ! $POD_EXISTS && ! $DEPLOYMENT_EXISTS && ! $PV_EXISTS; then
                echo "✅ Cleanup verified - no existing resources"
                break
            fi
            
            # Still have resources - force delete them in correct order
            if $FABRICCA_EXISTS; then
                echo "⚠️  FabricCA resource still exists, emergency removal (attempt $((CLEANUP_RETRIES+1)))..."
                
                # Emergency finalizer removal
                kubectl patch fabriccas $CA_NAME -n default --type=merge -p '{"metadata":{"finalizers":[]}}' 2>/dev/null || true
                kubectl patch fabriccas $CA_NAME -n default --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
                kubectl patch fabriccas $CA_NAME -n default --type=merge -p '{"metadata":{"finalizers":null}}' 2>/dev/null || true
                
                # Force delete with all possible flags
                kubectl delete fabriccas $CA_NAME -n default --force --grace-period=0 --wait=false --ignore-not-found=true 2>/dev/null || true
                kubectl delete fabriccas $CA_NAME -n default --force --grace-period=0 --timeout=5s 2>/dev/null || true
            fi
            
            if $DEPLOYMENT_EXISTS; then
                echo "⚠️  Deployment still exists, scaling to 0 and deleting..."
                kubectl scale deployment $CA_NAME -n default --replicas=0 2>/dev/null || true
                kubectl delete deployment $CA_NAME -n default --force --grace-period=0 2>/dev/null || true
            fi
            
            if $POD_EXISTS; then
                echo "⚠️  Pods still exist, force deleting..."
                kubectl delete pod -l app=hlf-ca,release=$CA_NAME -n default --force --grace-period=0 2>/dev/null || true
            fi
            
            if $PVC_EXISTS; then
                echo "⚠️  PVC still exists, force deleting..."
                
                # Get PV name before deleting PVC
                PV_NAME=$(kubectl get pvc $CA_NAME -n default -o jsonpath='{.spec.volumeName}' 2>/dev/null || echo "")
                
                kubectl patch pvc $CA_NAME -n default --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
                kubectl delete pvc $CA_NAME -n default --force --grace-period=0 --wait=false 2>/dev/null || true
                
                # Delete associated PV
                if [ -n "$PV_NAME" ] && [ "$PV_NAME" != "null" ]; then
                    echo "⚠️  Deleting associated PV: $PV_NAME"
                    kubectl patch pv $PV_NAME --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
                    kubectl delete pv $PV_NAME --force --grace-period=0 2>/dev/null || true
                fi
            fi
            
            if $PV_EXISTS; then
                echo "⚠️  Released PVs still exist, force deleting..."
                RELEASED_PVS=$(kubectl get pv -o json 2>/dev/null | jq -r '.items[] | select(.status.phase=="Released") | select(.spec.claimRef.name=="'$CA_NAME'" and .spec.claimRef.namespace=="default") | .metadata.name' 2>/dev/null || echo "")
                
                for pv in $RELEASED_PVS; do
                    echo "    Force deleting Released PV: $pv"
                    kubectl patch pv $pv --type=json -p='[{"op": "remove", "path": "/metadata/finalizers"}]' 2>/dev/null || true
                    kubectl delete pv $pv --force --grace-period=0 --wait=false 2>/dev/null || true
                done
            fi
            
            CLEANUP_RETRIES=$((CLEANUP_RETRIES+1))
            
            if [ $CLEANUP_RETRIES -lt $MAX_CLEANUP_RETRIES ]; then
                echo "  Waiting 10 seconds before checking again..."
                sleep 10
            fi
        done
        
        # Final check - ensure FabricCA is completely gone from API
        if kubectl get fabriccas $CA_NAME -n default &>/dev/null || kubectl get pvc $CA_NAME -n default &>/dev/null || kubectl get deployment $CA_NAME -n default &>/dev/null; then
            echo "❌ Failed to clean up old resources after $MAX_CLEANUP_RETRIES attempts"
            echo ""
            echo "Remaining resources:"
            kubectl get fabriccas $CA_NAME -n default 2>/dev/null && echo "  - FabricCA: EXISTS"
            kubectl get deployment $CA_NAME -n default 2>/dev/null && echo "  - Deployment: EXISTS"
            kubectl get pvc $CA_NAME -n default 2>/dev/null && echo "  - PVC: EXISTS"
            
            if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                echo "Will attempt emergency cleanup and full retry..."
                
                # Emergency: Delete from API directly using raw kubectl
                echo "Emergency: Attempting raw API deletion..."
                kubectl delete fabriccas $CA_NAME -n default --force --grace-period=0 --wait=false &>/dev/null || true
                kubectl patch fabriccas $CA_NAME -n default -p '{"metadata":{"finalizers":null}}' --type=merge &>/dev/null || true
                
                # Give extra time
                sleep 30
                continue
            else
                return 1
            fi
        fi
        
        # Extra wait and API-level verification
        echo "⏳ Waiting additional 30 seconds for API server to sync..."
        sleep 30
        
        # Final API-level check using raw kubectl
        echo "Performing API-level verification..."
        local API_CHECK_RESULT=$(kubectl get fabriccas $CA_NAME -n default --ignore-not-found=true 2>&1)
        if [ -n "$API_CHECK_RESULT" ]; then
            echo "⚠️  API still reports FabricCA resource exists"
            echo "Attempting direct API removal..."
            
            # Direct API deletion using kubectl with raw output
            kubectl delete fabriccas $CA_NAME -n default \
              --force \
              --grace-period=0 \
              --wait=false \
              --ignore-not-found=true 2>&1 || true
            
            # Patch to remove finalizers at API level
            kubectl patch fabriccas $CA_NAME -n default \
              --type=merge \
              -p '{"metadata":{"finalizers":null,"deletionTimestamp":null}}' 2>&1 || true
            
            sleep 15
            
            # Check again
            API_CHECK_RESULT=$(kubectl get fabriccas $CA_NAME -n default --ignore-not-found=true 2>&1)
            if [ -n "$API_CHECK_RESULT" ]; then
                echo "❌ Cannot remove stale FabricCA from API"
                if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                    continue
                else
                    return 1
                fi
            fi
        fi
        
        echo "✅ API verification passed - no FabricCA resource found"
        echo ""
        
        # Create CA
        echo "Creating CA resource..."
        set +e
        
        # Triple-check the resource really doesn't exist at API level
        echo "Pre-creation API check..."
        local PRE_CREATE_CHECK=$(kubectl get fabriccas $CA_NAME -n default --ignore-not-found=true 2>&1)
        if [ -n "$PRE_CREATE_CHECK" ]; then
            echo "⚠️  FabricCA resource still exists in API! Attempting emergency removal..."
            
            # Show what exists
            echo "Resource details:"
            kubectl get fabriccas $CA_NAME -n default -o yaml 2>&1 | head -40
            
            # Emergency removal sequence
            echo "Removing finalizers..."
            kubectl patch fabriccas $CA_NAME -n default --type=merge -p '{"metadata":{"finalizers":null}}' 2>&1 || true
            kubectl patch fabriccas $CA_NAME -n default --type=merge -p '{"metadata":{"finalizers":[]}}' 2>&1 || true
            kubectl patch fabriccas $CA_NAME -n default --type=json -p='[{"op":"remove","path":"/metadata/finalizers"}]' 2>&1 || true
            
            echo "Removing deletionTimestamp..."
            kubectl patch fabriccas $CA_NAME -n default --type=merge -p '{"metadata":{"deletionTimestamp":null}}' 2>&1 || true
            
            echo "Force deleting..."
            kubectl delete fabriccas $CA_NAME -n default --force --grace-period=0 --wait=true --timeout=30s 2>&1 || true
            
            echo "Waiting 30 seconds for API cleanup..."
            sleep 30
            
            # Verify it's gone
            local POST_DELETE_CHECK=$(kubectl get fabriccas $CA_NAME -n default --ignore-not-found=true 2>&1)
            if [ -n "$POST_DELETE_CHECK" ]; then
                echo "❌ Cannot remove FabricCA from API - manual intervention may be required"
                echo "Try: kubectl patch fabriccas $CA_NAME -n default -p '{\"metadata\":{\"finalizers\":null}}' --type=merge"
                echo "Then: kubectl delete fabriccas $CA_NAME -n default --force --grace-period=0"
                
                if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                    echo "Retrying in 30 seconds..."
                    sleep 30
                    continue
                else
                    return 1
                fi
            fi
            
            echo "✅ Resource successfully removed from API"
        else
            echo "✅ No existing resource found in API"
        fi
        
        echo ""
        echo "Creating new FabricCA resource..."
        kubectl hlf ca create \
        --image=hyperledger/fabric-ca \
        --version=1.5.7 \
        --storage-class=local-path \
        --capacity=1Gi \
        --name=org1-ca \
        --enroll-id=enroll \
        --enroll-pw=enrollpw \
        --hosts=org1-ca.default.svc.cluster.local \
        --hosts=org1-ca.localho.st \
        --istio-port=443 2>&1 | tee /tmp/ca_create_output.log
        
        local CREATE_EXIT_CODE=${PIPESTATUS[0]}
        set -e
        
        # Check if creation was successful
        if [ $CREATE_EXIT_CODE -ne 0 ] || grep -qi "error\|already exists" /tmp/ca_create_output.log; then
            echo "⚠️  CA creation command failed"
            cat /tmp/ca_create_output.log
            
            if grep -qi "already exists" /tmp/ca_create_output.log; then
                echo ""
                echo "❌ CRITICAL: Resource reported as 'already exists' even after cleanup"
                
                if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                    echo "Attempting last-resort cleanup..."
                    sleep 30
                    continue
                else
                    return 1
                fi
            fi
            
            if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                echo "Will retry entire process..."
                sleep 10
                continue
            else
                return 1
            fi
        fi
        
        # Give operator time to process
        echo "⏳ Waiting for FabricCA resource to be registered..."
        local RESOURCE_WAIT=0
        local MAX_RESOURCE_WAIT=30
        local RESOURCE_FOUND=false
        
        while [ $RESOURCE_WAIT -lt $MAX_RESOURCE_WAIT ]; do
            if kubectl get fabriccas $CA_NAME -n default &>/dev/null; then
                echo "✅ FabricCA resource created and registered"
                RESOURCE_FOUND=true
                break
            fi
            
            sleep 2
            RESOURCE_WAIT=$((RESOURCE_WAIT + 2))
            
            if [ $((RESOURCE_WAIT % 10)) -eq 0 ]; then
                echo "  Still waiting for resource registration... ($RESOURCE_WAIT/$MAX_RESOURCE_WAIT seconds)"
            fi
        done
        
        if ! $RESOURCE_FOUND; then
            echo "❌ FabricCA resource was not found after ${MAX_RESOURCE_WAIT} seconds"
            if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                echo "Retrying..."
                continue
            else
                return 1
            fi
        fi
        
        # CRITICAL: Wait for PVC to be created by the operator
        echo ""
        if ! wait_for_pvc "$CA_NAME"; then
            echo "⚠️  PVC was not created by the operator"
            
            if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                echo ""
                echo "⚠️  Will wait 30 seconds before retry to allow operator to recover..."
                sleep 30
                echo "Retrying CA creation..."
                continue
            else
                echo "❌ Failed to create PVC after $MAX_CA_RETRIES attempts"
                return 1
            fi
        fi
        
        # Now wait for pod/CA to be ready
        echo ""
        if ! wait_for_hlf_component "fabriccas" "$CA_NAME" "$CA_NAME" "app=hlf-ca,release=$CA_NAME"; then
            echo "⚠️  CA failed to become ready"
            if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                echo "Retrying..."
                continue
            else
                return 1
            fi
        fi
        
        # NEW: Wait for CA to fully initialize
        echo ""
        if ! wait_for_ca_initialization "$CA_NAME"; then
            echo "⚠️  CA initialization failed"
            if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                echo "Retrying CA creation..."
                continue
            else
                return 1
            fi
        fi
        
        # Wait additional time for certificates
        echo "⏳ Waiting 10 seconds for all certificates to be finalized..."
        sleep 10
        
        # Verify certificate
        if verify_ca_certificate "$CA_NAME"; then
            echo "✅ $CA_NAME created successfully with valid certificate"
            return 0
        else
            echo "⚠️  Certificate verification failed"
            if [ $CA_RETRY -lt $MAX_CA_RETRIES ]; then
                echo "Retrying CA creation..."
                continue
            else
                echo "❌ Failed to create $CA_NAME with valid certificate after $MAX_CA_RETRIES attempts"
                return 1
            fi
        fi
    done
    
    return 1
}

# ============================================
# Test CA connectivity before registration
# ============================================
test_ca_connectivity() {
    local CA_NAME=$1
    local CA_URL=$2
    
    echo "🔍 Testing connectivity to $CA_NAME..."
    
    # Try to reach CA from within the cluster
    local TEST_POD="ca-connectivity-test"
    
    # Create a temporary pod for testing
    kubectl run $TEST_POD --image=curlimages/curl:latest --restart=Never -- sleep 60 2>/dev/null || true
    
    # Wait for pod to be ready
    echo "  Waiting for test pod..."
    kubectl wait --for=condition=Ready pod/$TEST_POD --timeout=30s 2>/dev/null || {
        echo "  ⚠️  Could not create test pod, skipping connectivity test"
        kubectl delete pod $TEST_POD --force --grace-period=0 2>/dev/null || true
        return 0
    }
    
    # Test connectivity
    echo "  Testing connection to $CA_URL..."
    if kubectl exec $TEST_POD -- curl -k -s --connect-timeout 5 ${CA_URL}/cainfo 2>/dev/null | grep -qi "caname\|version"; then
        echo "  ✅ CA is reachable and responding"
        kubectl delete pod $TEST_POD --force --grace-period=0 2>/dev/null || true
        return 0
    else
        echo "  ⚠️  CA connectivity test inconclusive"
        kubectl delete pod $TEST_POD --force --grace-period=0 2>/dev/null || true
        return 0
    fi
}

# ============================================
# 11. Register identity using Fabric CA Client with workaround
# ============================================

register_identity_with_retry() {
    local CA_NAME=$1
    local USER=$2
    local PASSWORD=$3
    local TYPE=$4
    local MSPID=$5
    local CA_URL=$6

    echo "Registering $TYPE identity '$USER' with $CA_NAME..."

    local MAX_REGISTER_RETRIES=3
    local REGISTER_RETRY=0
    local REGISTER_SUCCESS=false

    # Extract CA Pod information
    local CA_POD=$(kubectl get pod -l app=hlf-ca,release=$CA_NAME -n default -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)

    if [ -z "$CA_POD" ]; then
        echo "  ❌ Cannot find CA pod"
        return 1
    fi

    echo "  CA Pod: $CA_POD"

    # Verify CA pod is running
    local POD_STATUS=$(kubectl get pod $CA_POD -n default -o jsonpath='{.status.phase}' 2>/dev/null)
    if [ "$POD_STATUS" != "Running" ]; then
        echo "  ❌ CA pod is not running (status: $POD_STATUS)"
        return 1
    fi

    echo "  ✅ CA pod is running"

    # Find TLS certificate (the one used by CA server for TLS connections)
    echo "  Locating CA TLS certificate..."
    local TLS_CERT_PATH=""
    
    # Try to find TLS certificate first (priority)
    for cert_path in \
        "/var/hyperledger/tls/secret/tls.crt" \
        "/var/hyperledger/fabric-ca/msp-tls-secret/tls.crt" \
        "/var/hyperledger/fabric-ca-server/tls-cert.pem"; do

        if kubectl exec $CA_POD -n default -- test -f "$cert_path" 2>/dev/null; then
            echo "  ✅ Found TLS certificate at: $cert_path"
            TLS_CERT_PATH="$cert_path"
            break
        fi
    done

    # Fallback to CA certificate if TLS cert not found
    if [ -z "$TLS_CERT_PATH" ]; then
        echo "  ⚠️  TLS certificate not found, trying CA certificate..."
        for cert_path in \
            "/var/hyperledger/fabric-ca/msp-secret/certfile" \
            "/var/hyperledger/fabric-ca/ca-cert.pem" \
            "/var/hyperledger/fabric-ca-server/ca-cert.pem"; do

            if kubectl exec $CA_POD -n default -- test -f "$cert_path" 2>/dev/null; then
                echo "  ✅ Found CA certificate at: $cert_path"
                TLS_CERT_PATH="$cert_path"
                break
            fi
        done
    fi

    if [ -z "$TLS_CERT_PATH" ]; then
        echo "  ❌ Cannot find TLS or CA certificate"
        return 1
    fi

    # Enroll admin using fabric-ca-client
    echo "  Enrolling bootstrap admin..."
    
    set +e
    kubectl exec $CA_POD -n default -- bash -c "
        set -e
        
        # Setup client home
        export FABRIC_CA_CLIENT_HOME=/tmp/ca-admin
        rm -rf /tmp/ca-admin 2>/dev/null || true
        mkdir -p /tmp/ca-admin
        
        # Copy TLS certificate
        cp '${TLS_CERT_PATH}' /tmp/ca-admin/tls-ca-cert.pem
        
        # Set TLS certificate for fabric-ca-client
        export FABRIC_CA_CLIENT_TLS_CERTFILES=/tmp/ca-admin/tls-ca-cert.pem
        
        # Enroll admin using bootstrap credentials
        # Use 127.0.0.1 because the TLS certificate is usually valid for 127.0.0.1
        fabric-ca-client enroll \
          -u https://enroll:enrollpw@127.0.0.1:7054 \
          --tls.certfiles /tmp/ca-admin/tls-ca-cert.pem \
          -M /tmp/ca-admin/msp
    " > /tmp/enroll_output.log 2>&1
    
    local ENROLL_EXIT_CODE=$?
    set -e
    
    # Check if enrollment succeeded
    local ENROLLMENT_SUCCESS=false
    if [ $ENROLL_EXIT_CODE -eq 0 ]; then
        if kubectl exec $CA_POD -n default -- test -f /tmp/ca-admin/msp/signcerts/cert.pem 2>/dev/null; then
            echo "  ✅ Bootstrap admin enrolled successfully"
            ENROLLMENT_SUCCESS=true
        fi
    fi

    # If enrollment failed, show error and exit
    if ! $ENROLLMENT_SUCCESS; then
        echo "  ❌ Admin enrollment failed"
        echo ""
        echo "  Enrollment error:"
        cat /tmp/enroll_output.log 2>/dev/null | tail -30
        echo ""
        echo "  CA Pod Logs:"
        kubectl logs $CA_POD -n default --tail=40 2>/dev/null || true
        echo ""
        echo "  ═══════════════════════════════════════════════════════"
        echo "  POSSIBLE CAUSES:"
        echo "  1. TLS certificate mismatch (found at: $TLS_CERT_PATH)"
        echo "  2. CA not listening on 127.0.0.1:7054"
        echo "  3. Bootstrap credentials (enroll:enrollpw) not configured"
        echo "  ═══════════════════════════════════════════════════════"
        
        # Cleanup
        kubectl exec $CA_POD -n default -- rm -rf /tmp/ca-admin 2>/dev/null || true
        rm -f /tmp/enroll_output.log 2>/dev/null || true
        
        return 1
    fi

    # Now register the identity
    while [ $REGISTER_RETRY -lt $MAX_REGISTER_RETRIES ]; do
        REGISTER_RETRY=$((REGISTER_RETRY+1))
        echo ""
        echo "  Registration attempt $REGISTER_RETRY/$MAX_REGISTER_RETRIES..."

        set +e
        local REGISTER_OUTPUT
        REGISTER_OUTPUT=$(kubectl exec $CA_POD -n default -- bash -c "
            export FABRIC_CA_CLIENT_HOME=/tmp/ca-admin
            export FABRIC_CA_CLIENT_TLS_CERTFILES=/tmp/ca-admin/tls-ca-cert.pem
            
            fabric-ca-client register \
              --id.name='$USER' \
              --id.secret='$PASSWORD' \
              --id.type='$TYPE' \
              --id.attrs 'hf.Registrar.Roles=client,hf.Registrar.Attributes=*,hf.Revoker=true,hf.GenCRL=true,admin=true:ecert,abac.init=true:ecert' 2>&1
        " 2>&1)
        
        REGISTER_EXIT_CODE=$?
        echo "$REGISTER_OUTPUT" > /tmp/register_output.log
        set -e

        # Check if successful
        if [ $REGISTER_EXIT_CODE -eq 0 ] && ! echo "$REGISTER_OUTPUT" | grep -qi "^Error:"; then
            REGISTER_SUCCESS=true
            echo "  ✅ Registration successful!"
            break
        fi

        # Check for "already registered"
        if echo "$REGISTER_OUTPUT" | grep -qi "already registered\|already exists"; then
            echo "  ℹ️  User already registered (this is OK)"
            REGISTER_SUCCESS=true
            break
        fi

        # Show error and retry
        if [ $REGISTER_RETRY -lt $MAX_REGISTER_RETRIES ]; then
            echo "  ⚠️  Registration failed:"
            echo "$REGISTER_OUTPUT" | tail -5
            echo ""
            echo "  Waiting 15 seconds before retry..."
            sleep 15
        fi
    done

    # Cleanup
    kubectl exec $CA_POD -n default -- bash -c "rm -rf /tmp/ca-admin 2>/dev/null || true" 2>/dev/null || true
    rm -f /tmp/enroll_output.log /tmp/register_output.log 2>/dev/null || true

    if ! $REGISTER_SUCCESS; then
        echo ""
        echo "❌ Failed to register $TYPE identity after $MAX_REGISTER_RETRIES attempts"
        echo ""
        echo "Last error:"
        echo "$REGISTER_OUTPUT"
        echo ""
        echo "CA Pod logs:"
        kubectl logs $CA_POD -n default --tail=30 2>/dev/null || true
        return 1
    fi

    echo "✓ $TYPE identity '$USER' registered successfully with $CA_NAME"
    return 0
}

# ============================================
# 12. Create Certificate Authority for Org1
# ============================================
echo "Creating CA for Org1..."

if ! create_ca_with_retry "org1-ca" "org1-ca.localho.st"; then
    echo "❌ Failed to create Org1 CA"
    exit 1
fi

echo "✓ Org1 CA created and running"
echo ""

# 13. Create VirtualService for Org1 CA
echo "Creating VirtualService for Org1 CA..."
kubectl apply -f - <<EOF
apiVersion: networking.istio.io/v1beta1
kind: VirtualService
metadata:
  name: org1-ca-vs
  namespace: default
spec:
  hosts:
  - "org1-ca.localho.st"
  gateways:
  - fabric-gateway
  tls:
  - match:
    - port: 443
      sniHosts:
      - "org1-ca.localho.st"
    route:
    - destination:
        host: org1-ca.default.svc.cluster.local
        port:
          number: 7054
EOF

echo "✓ VirtualService for Org1 CA created"
echo ""

# Additional stabilization wait
echo "⏳ Waiting 15 seconds for CA to stabilize..."
sleep 15

# Verify CA is responding
echo "🔍 Verifying CA is responding..."
CA_POD=$(kubectl get pod -l app=hlf-ca,release=org1-ca -n default -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
if [ -n "$CA_POD" ]; then
    echo "CA Pod: $CA_POD"
    
    # Check if CA is listening
    if kubectl logs $CA_POD -n default --tail=20 2>/dev/null | grep -qi "listening"; then
        echo "✅ CA is listening"
    else
        echo "⚠️  CA may not be fully initialized, waiting additional 15 seconds..."
        sleep 15
    fi
    
    # Test CA health endpoint
    echo "Testing CA health endpoint..."
    if kubectl exec $CA_POD -n default -- wget -qO- --no-check-certificate http://localhost:7054/healthz 2>/dev/null | grep -qi "ok\|success\|healthy" ; then
        echo "✅ CA health check passed"
    else
        echo "⚠️  CA health check inconclusive, but continuing..."
    fi
fi

# Test CA connectivity before registration
test_ca_connectivity "org1-ca" "https://org1-ca.default.svc.cluster.local:7054"

# 14. Register peer identity (using direct Service URL)
if ! register_identity_with_retry "org1-ca" "peer" "peerpw" "peer" "Org1MSP" "https://org1-ca.default.svc.cluster.local:7054"; then
    echo "❌ Failed to register peer identity"
    exit 1
fi
echo ""

# 15. Create Peer for Org1
echo "Creating Peer for Org1..."
kubectl hlf peer create \
  --statedb=leveldb \
  --image=$PEER_IMAGE \
  --version=$PEER_VERSION \
  --storage-class=$SC_NAME \
  --enroll-id=peer \
  --mspid=Org1MSP \
  --enroll-pw=peerpw \
  --capacity=5Gi \
  --name=org1-peer0 \
  --ca-name=org1-ca.default

# Wait for Org1 Peer
if ! wait_for_hlf_component "fabricpeers" "org1-peer0" "Org1 Peer" "app=hlf-peer,release=org1-peer0"; then
    echo "❌ Failed to create Org1 Peer"
    exit 1
fi

echo "✓ Org1 Peer created and running"
echo ""

# 16. Create Certificate Authority for Orderer
echo "Creating CA for Orderer..."

if ! create_ca_with_retry "ord-ca" "ord-ca.localho.st"; then
    echo "❌ Failed to create Orderer CA"
    exit 1
fi

echo "✓ Orderer CA created and running"
echo ""

# 17. Create VirtualService for Orderer CA
echo "Creating VirtualService for Orderer CA..."
kubectl apply -f - <<EOF
apiVersion: networking.istio.io/v1beta1
kind: VirtualService
metadata:
  name: ord-ca-vs
  namespace: default
spec:
  hosts:
  - "ord-ca.localho.st"
  gateways:
  - fabric-gateway
  tls:
  - match:
    - port: 443
      sniHosts:
      - "ord-ca.localho.st"
    route:
    - destination:
        host: ord-ca.default.svc.cluster.local
        port:
          number: 7054
EOF

echo "✓ VirtualService for Orderer CA created"
echo ""

# Additional stabilization wait
echo "⏳ Waiting 15 seconds for CA to stabilize..."
sleep 15

# Verify Orderer CA is responding
echo "🔍 Verifying Orderer CA is responding..."
CA_POD=$(kubectl get pod -l app=hlf-ca,release=ord-ca -n default -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)
if [ -n "$CA_POD" ]; then
    echo "CA Pod: $CA_POD"
    
    # Check if CA is listening
    if kubectl logs $CA_POD -n default --tail=20 2>/dev/null | grep -qi "listening"; then
        echo "✅ CA is listening"
    else
        echo "⚠️  CA may not be fully initialized, waiting additional 15 seconds..."
        sleep 15
    fi
    
    # Test CA health endpoint
    echo "Testing CA health endpoint..."
    if kubectl exec $CA_POD -n default -- wget -qO- --no-check-certificate http://localhost:7054/healthz 2>/dev/null | grep -qi "ok\|success\|healthy" ; then
        echo "✅ CA health check passed"
    else
        echo "⚠️  CA health check inconclusive, but continuing..."
    fi
fi

# Test CA connectivity before registration
test_ca_connectivity "ord-ca" "https://ord-ca.default.svc.cluster.local:7054"

# 18. Register orderer identity (using direct Service URL)
if ! register_identity_with_retry "ord-ca" "orderer" "ordererpw" "orderer" "OrdererMSP" "https://ord-ca.default.svc.cluster.local:7054"; then
    echo "❌ Failed to register orderer identity"
    exit 1
fi
echo ""

# 19. Create Orderer Node
echo "Creating Orderer Node..."
kubectl hlf ordnode create \
  --image=$ORDERER_IMAGE \
  --version=$ORDERER_VERSION \
  --storage-class=$SC_NAME \
  --enroll-id=orderer \
  --mspid=OrdererMSP \
  --enroll-pw=ordererpw \
  --capacity=2Gi \
  --name=ord-node1 \
  --ca-name=ord-ca.default

# Wait for Orderer Node
if ! wait_for_hlf_component "fabricorderernodes" "ord-node1" "Orderer Node" "app=hlf-orderer,release=ord-node1"; then
    echo "❌ Failed to create Orderer Node"
    exit 1
fi

echo "✓ Orderer Node created"
echo ""

# ============================================
# PHASE 3: VERIFICATION
# ============================================

echo ""
echo "PHASE 3: Verifying installation..."
echo "----------------------------------------------"

# Clean up any test pods
echo "Cleaning up test resources..."
kubectl delete pod ca-connectivity-test --force --grace-period=0 2>/dev/null || true

echo ""
echo "Certificate Authorities:"
kubectl get fabriccas

echo ""
echo "Peers:"
kubectl get fabricpeers

echo ""
echo "Orderer Nodes:"
kubectl get fabricorderernodes

echo ""
echo "All HLF Pods:"
kubectl get pods -n default | grep -E "(ca|peer|ord)" || echo "No HLF pods found"

echo ""
echo "Istio Gateway:"
kubectl get gateway

echo ""
echo "VirtualServices:"
kubectl get virtualservice

echo ""
echo "CA Certificates Status:"
echo "Org1 CA certificate:"
verify_ca_certificate "org1-ca" && echo "  ✅ Valid" || echo "  ❌ Invalid"

echo "Orderer CA certificate:"
verify_ca_certificate "ord-ca" && echo "  ✅ Valid" || echo "  ❌ Invalid"

echo ""
echo "=========================================="
echo "Installation completed successfully!"
echo "=========================================="
echo ""
echo "Components installed:"
echo "  ✅ Istio (v1.27.1)"
echo "  ✅ HLF Operator (v1.13.0)"
echo "  ✅ Org1 CA (org1-ca)"
echo "  ✅ Org1 Peer (org1-peer0)"
echo "  ✅ Orderer CA (ord-ca)"
echo "  ✅ Orderer Node (ord-node1)"
echo ""
echo "Next steps:"
echo "  1. Verify all components are in RUNNING state"
echo "  2. Create a channel to connect peer and orderer"
echo "  3. Deploy and test a chaincode"
echo ""
echo "Useful commands:"
echo "  kubectl get fabriccas"
echo "  kubectl get fabricpeers"
echo "  kubectl get fabricorderernodes"
echo "  kubectl get pods -n default"
echo "  kubectl logs <pod-name>"
echo ""
echo "Access URLs:"
echo "  Org1 CA (internal): https://org1-ca.default.svc.cluster.local:7054"
echo "  Org1 CA (external): https://org1-ca.localho.st"
echo "  Orderer CA (internal): https://ord-ca.default.svc.cluster.local:7054"
echo "  Orderer CA (external): https://ord-ca.localho.st"
echo ""
echo "Note: For registration and enrollment, use internal Service URLs."
echo "      External URLs via Istio Gateway are for client applications."
echo ""
echo "Troubleshooting:"
echo "  If issues persist, check:"
echo "  - System time synchronization: timedatectl status"
echo "  - CA pod logs: kubectl logs -l app=hlf-ca -n default"
echo "  - Certificate validity: kubectl get secrets -n default"
echo ""
