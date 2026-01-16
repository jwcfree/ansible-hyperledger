#!/bin/bash
# Hyperledger Fabric Network Setup Script
# Настраивает сеть с 3 организациями, 1 orderer и 1 каналом

set -e

echo "╔══════════════════════════════════════════════════════════════════╗"
echo "║       HYPERLEDGER FABRIC NETWORK SETUP SCRIPT                   ║"
echo "╚══════════════════════════════════════════════════════════════════╝"

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Функция ожидания готовности ресурса
wait_for_resource() {
    local resource_type=$1
    local resource_name=$2
    local max_retries=${3:-60}
    local retry=0
    
    log_info "Ожидание готовности $resource_type/$resource_name..."
    while [ $retry -lt $max_retries ]; do
        status=$(kubectl get $resource_type $resource_name -o jsonpath='{.status.status}' 2>/dev/null || echo "")
        if [ "$status" == "RUNNING" ]; then
            log_info "$resource_type/$resource_name готов!"
            return 0
        fi
        sleep 5
        retry=$((retry + 1))
    done
    log_error "$resource_type/$resource_name не стал готов за отведённое время"
    return 1
}

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 1: Базовая установка через Ansible
# ═══════════════════════════════════════════════════════════════════
#log_info "Этап 1: Запуск базовой установки через Ansible..."
#ansible-playbook playbook.yml --tags "cleanup,coredns,istio,hlf-operator,ca"
#
## Ожидание CA
#wait_for_resource "fabriccas.hlf.kungfusoftware.es" "org1-ca"
#wait_for_resource "fabriccas.hlf.kungfusoftware.es" "ord-ca"

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 2: Создание Orderer с Admin API
# ═══════════════════════════════════════════════════════════════════
#log_info "Этап 2: Создание Orderer с Admin API..."
#
## Регистрация orderer identity
#POD_NAME=$(kubectl get pods -n default -l app=hlf-ca,release=ord-ca -o jsonpath='{.items[0].metadata.name}')
#kubectl exec $POD_NAME -n default -- bash -c "
#    fabric-ca-client register \
#        --id.name=orderer \
#        --id.secret=ordererpw \
#        --id.type=orderer \
#        -u https://localhost:7054 \
#        --tls.certfiles /var/hyperledger/tls/secret/tls.crt \
#        -M /tmp/admin/msp 2>/dev/null || true
#"
#
#kubectl hlf ordnode create \
#    --image=hyperledger/fabric-orderer \
#    --version=2.5.10 \
#    --storage-class=local-path \
#    --enroll-id=orderer \
#    --mspid=OrdererMSP \
#    --enroll-pw=ordererpw \
#    --capacity=2Gi \
#    --name=ord-node1 \
#    --ca-name=ord-ca.default \
#    --ca-port=7054 \
#    --admin-hosts=ord-node1-admin.default
#
#wait_for_resource "fabricorderernodes.hlf.kungfusoftware.es" "ord-node1"

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 3: Создание Peer для Org1
# ═══════════════════════════════════════════════════════════════════
#log_info "Этап 3: Создание Peer для Org1..."
#ansible-playbook playbook.yml --tags peer
#
#wait_for_resource "fabricpeers.hlf.kungfusoftware.es" "org1-peer0"

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 4: Создание Org2
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 4: Создание Org2 (CA + Peer)..."

kubectl hlf ca create \
    --image=hyperledger/fabric-ca \
    --version=1.5.15 \
    --storage-class=local-path \
    --capacity=1Gi \
    --name=org2-ca \
    --enroll-id=enroll \
    --enroll-pw=enrollpw \
    --hosts=org2-ca.default.svc.cluster.local \
    --hosts=org2-ca.localho.st \
    --istio-port=443

wait_for_resource "fabriccas.hlf.kungfusoftware.es" "org2-ca"

# Port-forward и регистрация
kubectl port-forward svc/org2-ca 7056:7054 -n default &
PF_PID=$!
sleep 5

kubectl hlf ca register --name=org2-ca --namespace=default \
    --user=peer --secret=peerpw --type=peer \
    --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org2MSP \
    --ca-url="https://localhost:7056" || true

kubectl hlf ca register --name=org2-ca --namespace=default \
    --user=org2-admin --secret=org2adminpw --type=admin \
    --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org2MSP \
    --ca-url="https://localhost:7056" || true

kubectl hlf peer create \
    --statedb=leveldb \
    --image=hyperledger/fabric-peer \
    --version=2.5.10 \
    --storage-class=local-path \
    --enroll-id=peer \
    --mspid=Org2MSP \
    --enroll-pw=peerpw \
    --capacity=5Gi \
    --name=org2-peer0 \
    --ca-name=org2-ca.default \
    --ca-port=7054

wait_for_resource "fabricpeers.hlf.kungfusoftware.es" "org2-peer0"

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 5: Создание Org3
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 5: Создание Org3 (CA + Peer)..."

kubectl hlf ca create \
    --image=hyperledger/fabric-ca \
    --version=1.5.15 \
    --storage-class=local-path \
    --capacity=1Gi \
    --name=org3-ca \
    --enroll-id=enroll \
    --enroll-pw=enrollpw \
    --hosts=org3-ca.default.svc.cluster.local \
    --hosts=org3-ca.localho.st \
    --istio-port=443

wait_for_resource "fabriccas.hlf.kungfusoftware.es" "org3-ca"

# Port-forward и регистрация
kubectl port-forward svc/org3-ca 7057:7054 -n default &
sleep 5

kubectl hlf ca register --name=org3-ca --namespace=default \
    --user=peer --secret=peerpw --type=peer \
    --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org3MSP \
    --ca-url="https://localhost:7057" || true

kubectl hlf ca register --name=org3-ca --namespace=default \
    --user=org3-admin --secret=org3adminpw --type=admin \
    --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org3MSP \
    --ca-url="https://localhost:7057" || true

kubectl hlf peer create \
    --statedb=leveldb \
    --image=hyperledger/fabric-peer \
    --version=2.5.10 \
    --storage-class=local-path \
    --enroll-id=peer \
    --mspid=Org3MSP \
    --enroll-pw=peerpw \
    --capacity=5Gi \
    --name=org3-peer0 \
    --ca-name=org3-ca.default \
    --ca-port=7054

wait_for_resource "fabricpeers.hlf.kungfusoftware.es" "org3-peer0"

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 6: Enroll Admin идентичностей
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 6: Enroll Admin идентичностей..."

# Убедимся что port-forward запущены
kubectl port-forward svc/org1-ca 7054:7054 -n default &
kubectl port-forward svc/ord-ca 7055:7054 -n default &
sleep 5

# Org1 Admin
kubectl hlf ca register --name=org1-ca --namespace=default \
    --user=org1-admin --secret=org1adminpw --type=admin \
    --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org1MSP \
    --ca-url="https://localhost:7054" || true

kubectl hlf ca enroll --name=org1-ca --namespace=default \
    --user=org1-admin --secret=org1adminpw --mspid=Org1MSP \
    --ca-url="https://localhost:7054" \
    --output=/tmp/org1-admin.yaml

kubectl create secret generic org1-admin-secret \
    --from-file=user.yaml=/tmp/org1-admin.yaml -n default --dry-run=client -o yaml | kubectl apply -f -

# Orderer Admin
kubectl hlf ca register --name=ord-ca --namespace=default \
    --user=orderer-admin --secret=ordereradminpw --type=admin \
    --enroll-id=enroll --enroll-secret=enrollpw --mspid=OrdererMSP \
    --ca-url="https://localhost:7055" || true

kubectl hlf ca enroll --name=ord-ca --namespace=default \
    --user=orderer-admin --secret=ordereradminpw --mspid=OrdererMSP \
    --ca-url="https://localhost:7055" \
    --output=/tmp/orderer-admin.yaml

kubectl hlf ca enroll --name=ord-ca --namespace=default \
    --user=orderer-admin --secret=ordereradminpw --mspid=OrdererMSP \
    --ca-url="https://localhost:7055" \
    --ca-name=tlsca \
    --output=/tmp/orderer-admin-tls.yaml

kubectl create secret generic orderer-admin-secret \
    --from-file=user.yaml=/tmp/orderer-admin.yaml -n default --dry-run=client -o yaml | kubectl apply -f -
kubectl create secret generic orderer-admin-tls-secret \
    --from-file=user.yaml=/tmp/orderer-admin-tls.yaml -n default --dry-run=client -o yaml | kubectl apply -f -

# Org2 Admin
kubectl hlf ca enroll --name=org2-ca --namespace=default \
    --user=org2-admin --secret=org2adminpw --mspid=Org2MSP \
    --ca-url="https://localhost:7056" \
    --output=/tmp/org2-admin.yaml

kubectl create secret generic org2-admin-secret \
    --from-file=user.yaml=/tmp/org2-admin.yaml -n default --dry-run=client -o yaml | kubectl apply -f -

# Org3 Admin
kubectl hlf ca enroll --name=org3-ca --namespace=default \
    --user=org3-admin --secret=org3adminpw --mspid=Org3MSP \
    --ca-url="https://localhost:7057" \
    --output=/tmp/org3-admin.yaml

kubectl create secret generic org3-admin-secret \
    --from-file=user.yaml=/tmp/org3-admin.yaml -n default --dry-run=client -o yaml | kubectl apply -f -

log_info "Все Admin идентичности созданы!"

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 7: Обновление CoreDNS
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 7: Обновление CoreDNS..."

kubectl apply -f - << 'EOF'
apiVersion: v1
kind: ConfigMap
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
        rewrite name ord-node1-admin.default istio-ingressgateway.istio-system.svc.cluster.local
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

kubectl rollout restart deployment coredns -n kube-system
sleep 15

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 8: Создание канала и присоединение peers
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 8: Создание канала..."

# Получение TLS сертификата orderer
ORD_TLS_CERT=$(kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node1 -n default -o jsonpath='{.status.tlsCert}')

# Создание FabricMainChannel через Python (для корректного форматирования)
python3 << PYEOF
import yaml

ord_tls_cert = """$ORD_TLS_CERT"""

channel_config = {
    'apiVersion': 'hlf.kungfusoftware.es/v1alpha1',
    'kind': 'FabricMainChannel',
    'metadata': {'name': 'mychannel'},
    'spec': {
        'name': 'mychannel',
        'adminOrdererOrganizations': [{'mspID': 'OrdererMSP'}],
        'adminPeerOrganizations': [{'mspID': 'Org1MSP'}, {'mspID': 'Org2MSP'}, {'mspID': 'Org3MSP'}],
        'identities': {
            'OrdererMSP': {'secretKey': 'user.yaml', 'secretName': 'orderer-admin-secret', 'secretNamespace': 'default'},
            'OrdererMSP-tls': {'secretKey': 'user.yaml', 'secretName': 'orderer-admin-tls-secret', 'secretNamespace': 'default'},
            'Org1MSP': {'secretKey': 'user.yaml', 'secretName': 'org1-admin-secret', 'secretNamespace': 'default'},
            'Org2MSP': {'secretKey': 'user.yaml', 'secretName': 'org2-admin-secret', 'secretNamespace': 'default'},
            'Org3MSP': {'secretKey': 'user.yaml', 'secretName': 'org3-admin-secret', 'secretNamespace': 'default'}
        },
        'peerOrganizations': [
            {'mspID': 'Org1MSP', 'caName': 'org1-ca', 'caNamespace': 'default'},
            {'mspID': 'Org2MSP', 'caName': 'org2-ca', 'caNamespace': 'default'},
            {'mspID': 'Org3MSP', 'caName': 'org3-ca', 'caNamespace': 'default'}
        ],
        'ordererOrganizations': [{
            'mspID': 'OrdererMSP', 'caName': 'ord-ca', 'caNamespace': 'default',
            'ordererEndpoints': ['ord-node1.default:7050'],
            'orderersToJoin': [{'name': 'ord-node1', 'namespace': 'default'}],
            'externalOrderersToJoin': []
        }],
        'externalOrdererOrganizations': [],
        'externalPeerOrganizations': [],
        'orderers': [{'host': 'ord-node1.default', 'port': 7050, 'tlsCert': ord_tls_cert}],
        'channelConfig': {
            'capabilities': ['V2_0'],
            'policies': {
                'Readers': {'type': 'ImplicitMeta', 'rule': 'ANY Readers', 'modPolicy': 'Admins'},
                'Writers': {'type': 'ImplicitMeta', 'rule': 'ANY Writers', 'modPolicy': 'Admins'},
                'Admins': {'type': 'ImplicitMeta', 'rule': 'MAJORITY Admins', 'modPolicy': 'Admins'}
            },
            'application': {
                'capabilities': ['V2_0'],
                'policies': {
                    'Readers': {'type': 'ImplicitMeta', 'rule': 'ANY Readers', 'modPolicy': 'Admins'},
                    'Writers': {'type': 'ImplicitMeta', 'rule': 'ANY Writers', 'modPolicy': 'Admins'},
                    'Admins': {'type': 'ImplicitMeta', 'rule': 'MAJORITY Admins', 'modPolicy': 'Admins'},
                    'LifecycleEndorsement': {'type': 'ImplicitMeta', 'rule': 'MAJORITY Endorsement', 'modPolicy': 'Admins'},
                    'Endorsement': {'type': 'ImplicitMeta', 'rule': 'MAJORITY Endorsement', 'modPolicy': 'Admins'}
                }
            },
            'orderer': {
                'ordererType': 'etcdraft', 'state': 'STATE_NORMAL', 'capabilities': ['V2_0'],
                'batchSize': {'maxMessageCount': 100, 'absoluteMaxBytes': 1048576, 'preferredMaxBytes': 524288},
                'batchTimeout': '2s',
                'etcdRaft': {'options': {'tickInterval': '500ms', 'electionTick': 10, 'heartbeatTick': 1, 'maxInflightBlocks': 5, 'snapshotIntervalSize': 16777216}},
                'policies': {
                    'Readers': {'type': 'ImplicitMeta', 'rule': 'ANY Readers', 'modPolicy': 'Admins'},
                    'Writers': {'type': 'ImplicitMeta', 'rule': 'ANY Writers', 'modPolicy': 'Admins'},
                    'Admins': {'type': 'ImplicitMeta', 'rule': 'MAJORITY Admins', 'modPolicy': 'Admins'},
                    'BlockValidation': {'type': 'ImplicitMeta', 'rule': 'ANY Writers', 'modPolicy': 'Admins'}
                }
            }
        }
    }
}

with open('/tmp/mychannel.yaml', 'w') as f:
    yaml.dump(channel_config, f, default_flow_style=False)
PYEOF

kubectl apply -f /tmp/mychannel.yaml
sleep 30

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 9: Присоединение peers к каналу
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 9: Присоединение peers к каналу..."

ORD_TLS_CERT=$(kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node1 -n default -o jsonpath='{.status.tlsCert}')
ORG1_TLS_CA=$(kubectl get fabriccas.hlf.kungfusoftware.es org1-ca -n default -o jsonpath='{.status.tlsca_cert}')
ORG2_TLS_CA=$(kubectl get fabriccas.hlf.kungfusoftware.es org2-ca -n default -o jsonpath='{.status.tlsca_cert}')
ORG3_TLS_CA=$(kubectl get fabriccas.hlf.kungfusoftware.es org3-ca -n default -o jsonpath='{.status.tlsca_cert}')

python3 << PYEOF
import yaml

ord_tls_cert = """$ORD_TLS_CERT"""
org1_tls_ca = """$ORG1_TLS_CA"""
org2_tls_ca = """$ORG2_TLS_CA"""
org3_tls_ca = """$ORG3_TLS_CA"""

for org_num, tls_ca in [('1', org1_tls_ca), ('2', org2_tls_ca), ('3', org3_tls_ca)]:
    follower = {
        'apiVersion': 'hlf.kungfusoftware.es/v1alpha1',
        'kind': 'FabricFollowerChannel',
        'metadata': {'name': f'mychannel-org{org_num}'},
        'spec': {
            'name': 'mychannel',
            'mspId': f'Org{org_num}MSP',
            'hlfIdentity': {'secretKey': 'user.yaml', 'secretName': f'org{org_num}-admin-secret', 'secretNamespace': 'default'},
            'orderers': [{'url': 'grpcs://ord-node1.default:7050', 'certificate': ord_tls_cert}],
            'peersToJoin': [],
            'externalPeersToJoin': [{'url': f'grpcs://org{org_num}-peer0.default:7051', 'tlsCACert': tls_ca}],
            'anchorPeers': [{'host': f'org{org_num}-peer0.default', 'port': 7051}]
        }
    }
    with open(f'/tmp/follower-org{org_num}.yaml', 'w') as f:
        yaml.dump(follower, f, default_flow_style=False)
PYEOF

kubectl apply -f /tmp/follower-org1.yaml
kubectl apply -f /tmp/follower-org2.yaml
kubectl apply -f /tmp/follower-org3.yaml

sleep 30

# ═══════════════════════════════════════════════════════════════════
# ФИНАЛ: Проверка статуса
# ═══════════════════════════════════════════════════════════════════
echo ""
echo "╔══════════════════════════════════════════════════════════════════╗"
echo "║                    УСТАНОВКА ЗАВЕРШЕНА!                          ║"
echo "╚══════════════════════════════════════════════════════════════════╝"
echo ""

echo "📋 Certificate Authorities:"
kubectl get fabriccas.hlf.kungfusoftware.es -o wide
echo ""
echo "🖥️  Peers:"
kubectl get fabricpeers.hlf.kungfusoftware.es -o wide
echo ""
echo "📦 Orderers:"
kubectl get fabricorderernodes.hlf.kungfusoftware.es -o wide
echo ""
echo "📡 Channels:"
kubectl get fabricmainchannels.hlf.kungfusoftware.es -o wide
echo ""
echo "🔗 Channel Memberships:"
kubectl get fabricfollowerchannels.hlf.kungfusoftware.es -o wide
echo ""

# Cleanup port-forward processes
pkill -f "kubectl port-forward" || true

log_info "Готово! Сеть Hyperledger Fabric развёрнута."
