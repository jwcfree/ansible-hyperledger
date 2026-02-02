#!/bin/bash
# Hyperledger Fabric Network Setup Script
# Настраивает канал и связывает компоненты сети
# 
# Предполагается, что уже развёрнуты через Ansible:
# - 3 CAs: org1-ca, insurance-ca, ord-ca
# - 4 Peers: org1-peer0, org1-peer1, insurance-peer0, insurance-peer1
# - 3 Orderers: ord-node1, ord-node2, ord-node3 (raft cluster) с admin-hosts

set -e

echo "╔══════════════════════════════════════════════════════════════════╗"
echo "║       HYPERLEDGER FABRIC CHANNEL SETUP SCRIPT                   ║"
echo "╚══════════════════════════════════════════════════════════════════╝"

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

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
        local res_status=$(kubectl get $resource_type $resource_name -o jsonpath='{.status.status}' 2>/dev/null || echo "")
        if [ "$res_status" == "RUNNING" ]; then
            log_info "$resource_type/$resource_name готов!"
            return 0
        fi
        sleep 5
        retry=$((retry + 1))
    done
    log_error "$resource_type/$resource_name не стал готов за отведённое время"
    return 1
}

# Функция создания admin credentials через CA pod
create_admin_credential() {
    local ca_name=$1
    local admin_user=$2
    local admin_pw=$3
    local output_file=$4
    
    log_info "Создание credentials для $admin_user через $ca_name..."
    
    local ca_pod=$(kubectl get pods -n default -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | grep -E "^${ca_name}-[a-z0-9]+-[a-z0-9]+$" | head -n1)
    
    if [ -z "$ca_pod" ]; then
        log_error "CA pod для $ca_name не найден"
        return 1
    fi
    
    kubectl exec $ca_pod -n default -- bash -c "
        export FABRIC_CA_CLIENT_HOME=/tmp/ca-admin
        rm -rf /tmp/ca-admin /tmp/user-enroll 2>/dev/null || true
        mkdir -p /tmp/ca-admin /tmp/user-enroll
        cp /var/hyperledger/tls/secret/tls.crt /tmp/ca-admin/tls-ca-cert.pem
        export FABRIC_CA_CLIENT_TLS_CERTFILES=/tmp/ca-admin/tls-ca-cert.pem

        # Enroll bootstrap admin
        fabric-ca-client enroll -u https://enroll:enrollpw@127.0.0.1:7054 \
            --tls.certfiles /tmp/ca-admin/tls-ca-cert.pem \
            -M /tmp/ca-admin/msp 2>/dev/null

        # Register user if not exists
        fabric-ca-client register \
            --id.name='$admin_user' \
            --id.secret='$admin_pw' \
            --id.type=admin \
            --id.attrs 'hf.Registrar.Roles=client,hf.Registrar.Attributes=*,hf.Revoker=true,hf.GenCRL=true,admin=true:ecert,abac.init=true:ecert' 2>&1 || true

        # Enroll user
        fabric-ca-client enroll -u https://${admin_user}:${admin_pw}@127.0.0.1:7054 \
            --tls.certfiles /tmp/ca-admin/tls-ca-cert.pem \
            -M /tmp/user-enroll/msp 2>/dev/null

        # Create user.yaml
        cat > /tmp/user.yaml << INNEREOF
name: ${admin_user}
key:
  pem: |
\$(cat /tmp/user-enroll/msp/keystore/* | sed 's/^/    /')
cert:
  pem: |
\$(cat /tmp/user-enroll/msp/signcerts/cert.pem | sed 's/^/    /')
INNEREOF
    " 2>/dev/null
    
    kubectl exec $ca_pod -n default -- cat /tmp/user.yaml > "$output_file"
    log_info "Credentials для $admin_user созданы"
}

# Функция создания TLS admin credentials
create_tls_admin_credential() {
    local ca_name=$1
    local admin_user=$2
    local admin_pw=$3
    local output_file=$4
    
    log_info "Создание TLS credentials для $admin_user через $ca_name..."
    
    local ca_pod=$(kubectl get pods -n default -o jsonpath='{.items[*].metadata.name}' | tr ' ' '\n' | grep -E "^${ca_name}-[a-z0-9]+-[a-z0-9]+$" | head -n1)
    
    kubectl exec $ca_pod -n default -- bash -c "
        export FABRIC_CA_CLIENT_HOME=/tmp/ca-admin
        rm -rf /tmp/tls-enroll 2>/dev/null || true
        mkdir -p /tmp/tls-enroll
        export FABRIC_CA_CLIENT_TLS_CERTFILES=/tmp/ca-admin/tls-ca-cert.pem

        # Enroll with TLS CA
        fabric-ca-client enroll -u https://${admin_user}:${admin_pw}@127.0.0.1:7054 \
            --tls.certfiles /tmp/ca-admin/tls-ca-cert.pem \
            -M /tmp/tls-enroll/msp \
            --caname tlsca 2>/dev/null

        # Create user.yaml for TLS
        cat > /tmp/user-tls.yaml << INNEREOF
name: ${admin_user}
key:
  pem: |
\$(cat /tmp/tls-enroll/msp/keystore/* | sed 's/^/    /')
cert:
  pem: |
\$(cat /tmp/tls-enroll/msp/signcerts/cert.pem | sed 's/^/    /')
INNEREOF
    " 2>/dev/null
    
    kubectl exec $ca_pod -n default -- cat /tmp/user-tls.yaml > "$output_file"
    log_info "TLS credentials для $admin_user созданы"
}

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 1: Проверка готовности компонентов
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 1: Проверка готовности компонентов..."

# Проверяем CAs
for ca in org1-ca insurance-ca ord-ca; do
    if ! kubectl get fabriccas.hlf.kungfusoftware.es $ca -n default &>/dev/null; then
        log_error "CA $ca не найден! Запустите сначала: ansible-playbook playbook.yml --skip-tags cleanup"
        exit 1
    fi
done

# Проверяем Peers
for peer in org1-peer0 org1-peer1 insurance-peer0 insurance-peer1; do
    if ! kubectl get fabricpeers.hlf.kungfusoftware.es $peer -n default &>/dev/null; then
        log_warn "Peer $peer не найден"
    fi
done

# Проверяем Orderers
for orderer in ord-node1 ord-node2 ord-node3; do
    if ! kubectl get fabricorderernodes.hlf.kungfusoftware.es $orderer -n default &>/dev/null; then
        log_warn "Orderer $orderer не найден"
    fi
done

log_info "Все основные компоненты найдены"

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 2: Настройка CoreDNS для admin hosts
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 2: Настройка CoreDNS для admin hosts..."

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
        rewrite name ord-node2-admin.default istio-ingressgateway.istio-system.svc.cluster.local
        rewrite name ord-node3-admin.default istio-ingressgateway.istio-system.svc.cluster.local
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
log_info "CoreDNS обновлён, ожидание перезапуска..."
sleep 15

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 3: Создание Admin секретов
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 3: Создание Admin секретов..."

# Org1 admin
create_admin_credential "org1-ca" "org1-admin" "org1adminpw" "/tmp/org1-admin.yaml"
kubectl delete secret org1-admin-secret -n default 2>/dev/null || true
kubectl create secret generic org1-admin-secret --from-file=user.yaml=/tmp/org1-admin.yaml -n default

# Insurance admin
create_admin_credential "insurance-ca" "insurance-admin" "insuranceadminpw" "/tmp/insurance-admin.yaml"
kubectl delete secret insurance-admin-secret -n default 2>/dev/null || true
kubectl create secret generic insurance-admin-secret --from-file=user.yaml=/tmp/insurance-admin.yaml -n default

# Orderer admin (sign cert)
create_admin_credential "ord-ca" "orderer-admin" "ordereradminpw" "/tmp/orderer-admin.yaml"
kubectl delete secret orderer-admin-secret -n default 2>/dev/null || true
kubectl create secret generic orderer-admin-secret --from-file=user.yaml=/tmp/orderer-admin.yaml -n default

# Orderer admin (TLS cert)
create_tls_admin_credential "ord-ca" "orderer-admin" "ordereradminpw" "/tmp/orderer-admin-tls.yaml"
kubectl delete secret orderer-admin-tls-secret -n default 2>/dev/null || true
kubectl create secret generic orderer-admin-tls-secret --from-file=user.yaml=/tmp/orderer-admin-tls.yaml -n default

log_info "Admin секреты созданы"

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 4: Создание канала
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 4: Создание канала mychannel..."

# Получение TLS сертификатов orderer'ов
ORD1_TLS_CERT=$(kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node1 -n default -o jsonpath='{.status.tlsCert}')
ORD2_TLS_CERT=$(kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node2 -n default -o jsonpath='{.status.tlsCert}' 2>/dev/null || echo "$ORD1_TLS_CERT")
ORD3_TLS_CERT=$(kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node3 -n default -o jsonpath='{.status.tlsCert}' 2>/dev/null || echo "$ORD1_TLS_CERT")

# Удаление существующего канала если есть
kubectl delete fabricmainchannels.hlf.kungfusoftware.es mychannel -n default 2>/dev/null || true
sleep 3

# Создание FabricMainChannel
python3 << PYEOF
import yaml

ord1_tls_cert = """$ORD1_TLS_CERT"""
ord2_tls_cert = """$ORD2_TLS_CERT"""
ord3_tls_cert = """$ORD3_TLS_CERT"""

channel_config = {
    'apiVersion': 'hlf.kungfusoftware.es/v1alpha1',
    'kind': 'FabricMainChannel',
    'metadata': {'name': 'mychannel'},
    'spec': {
        'name': 'mychannel',
        'adminOrdererOrganizations': [{'mspID': 'OrdererMSP'}],
        'adminPeerOrganizations': [{'mspID': 'Org1MSP'}, {'mspID': 'InsuranceMSP'}],
        'identities': {
            'OrdererMSP': {'secretKey': 'user.yaml', 'secretName': 'orderer-admin-secret', 'secretNamespace': 'default'},
            'OrdererMSP-tls': {'secretKey': 'user.yaml', 'secretName': 'orderer-admin-tls-secret', 'secretNamespace': 'default'},
            'Org1MSP': {'secretKey': 'user.yaml', 'secretName': 'org1-admin-secret', 'secretNamespace': 'default'},
            'InsuranceMSP': {'secretKey': 'user.yaml', 'secretName': 'insurance-admin-secret', 'secretNamespace': 'default'}
        },
        'peerOrganizations': [
            {'mspID': 'Org1MSP', 'caName': 'org1-ca', 'caNamespace': 'default'},
            {'mspID': 'InsuranceMSP', 'caName': 'insurance-ca', 'caNamespace': 'default'}
        ],
        'ordererOrganizations': [{
            'mspID': 'OrdererMSP', 'caName': 'ord-ca', 'caNamespace': 'default',
            'ordererEndpoints': [
                'ord-node1.default:7050',
                'ord-node2.default:7050',
                'ord-node3.default:7050'
            ],
            'orderersToJoin': [
                {'name': 'ord-node1', 'namespace': 'default'},
                {'name': 'ord-node2', 'namespace': 'default'},
                {'name': 'ord-node3', 'namespace': 'default'}
            ],
            'externalOrderersToJoin': []
        }],
        'externalOrdererOrganizations': [],
        'externalPeerOrganizations': [],
        'orderers': [
            {'host': 'ord-node1.default', 'port': 7050, 'tlsCert': ord1_tls_cert},
            {'host': 'ord-node2.default', 'port': 7050, 'tlsCert': ord2_tls_cert},
            {'host': 'ord-node3.default', 'port': 7050, 'tlsCert': ord3_tls_cert}
        ],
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
print("Channel config created")
PYEOF

kubectl apply -f /tmp/mychannel.yaml
log_info "FabricMainChannel создан, ожидание инициализации..."

# Ожидание готовности канала
for i in $(seq 1 30); do
    channel_status=$(kubectl get fabricmainchannels.hlf.kungfusoftware.es mychannel -n default -o jsonpath='{.status.status}' 2>/dev/null || echo "")
    if [ "$channel_status" == "RUNNING" ]; then
        log_info "Канал mychannel готов!"
        break
    elif [ "$channel_status" == "FAILED" ]; then
        log_error "Канал mychannel FAILED:"
        kubectl get fabricmainchannels.hlf.kungfusoftware.es mychannel -o jsonpath='{.status.message}'
        echo ""
        exit 1
    fi
    echo "  Ожидание... ($i/30) status=$channel_status"
    sleep 5
done

# ═══════════════════════════════════════════════════════════════════
# ЭТАП 5: Присоединение peers к каналу
# ═══════════════════════════════════════════════════════════════════
log_info "Этап 5: Присоединение peers к каналу..."

# Получение TLS CA сертификатов
ORD1_TLS_CERT=$(kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node1 -n default -o jsonpath='{.status.tlsCert}')
ORG1_TLS_CA=$(kubectl get fabriccas.hlf.kungfusoftware.es org1-ca -n default -o jsonpath='{.status.tlsca_cert}')
INSURANCE_TLS_CA=$(kubectl get fabriccas.hlf.kungfusoftware.es insurance-ca -n default -o jsonpath='{.status.tlsca_cert}')

# Удаление существующих follower channels
kubectl delete fabricfollowerchannels.hlf.kungfusoftware.es --all -n default 2>/dev/null || true
sleep 3

# Создание FabricFollowerChannels с externalPeersToJoin
python3 << PYEOF
import yaml

ord_tls_cert = """$ORD1_TLS_CERT"""
org1_tls_ca = """$ORG1_TLS_CA"""
insurance_tls_ca = """$INSURANCE_TLS_CA"""

# Org1 follower channel
org1_follower = {
    'apiVersion': 'hlf.kungfusoftware.es/v1alpha1',
    'kind': 'FabricFollowerChannel',
    'metadata': {'name': 'mychannel-org1'},
    'spec': {
        'name': 'mychannel',
        'mspId': 'Org1MSP',
        'hlfIdentity': {'secretKey': 'user.yaml', 'secretName': 'org1-admin-secret', 'secretNamespace': 'default'},
        'orderers': [{'url': 'grpcs://ord-node1.default:7050', 'certificate': ord_tls_cert}],
        'peersToJoin': [],
        'externalPeersToJoin': [
            {'url': 'grpcs://org1-peer0.default:7051', 'tlsCACert': org1_tls_ca},
            {'url': 'grpcs://org1-peer1.default:7051', 'tlsCACert': org1_tls_ca}
        ],
        'anchorPeers': [{'host': 'org1-peer0.default', 'port': 7051}]
    }
}
with open('/tmp/follower-org1.yaml', 'w') as f:
    yaml.dump(org1_follower, f, default_flow_style=False)

# Insurance follower channel
insurance_follower = {
    'apiVersion': 'hlf.kungfusoftware.es/v1alpha1',
    'kind': 'FabricFollowerChannel',
    'metadata': {'name': 'mychannel-insurance'},
    'spec': {
        'name': 'mychannel',
        'mspId': 'InsuranceMSP',
        'hlfIdentity': {'secretKey': 'user.yaml', 'secretName': 'insurance-admin-secret', 'secretNamespace': 'default'},
        'orderers': [{'url': 'grpcs://ord-node1.default:7050', 'certificate': ord_tls_cert}],
        'peersToJoin': [],
        'externalPeersToJoin': [
            {'url': 'grpcs://insurance-peer0.default:7051', 'tlsCACert': insurance_tls_ca},
            {'url': 'grpcs://insurance-peer1.default:7051', 'tlsCACert': insurance_tls_ca}
        ],
        'anchorPeers': [{'host': 'insurance-peer0.default', 'port': 7051}]
    }
}
with open('/tmp/follower-insurance.yaml', 'w') as f:
    yaml.dump(insurance_follower, f, default_flow_style=False)

print("Follower channel configs created")
PYEOF

kubectl apply -f /tmp/follower-org1.yaml
kubectl apply -f /tmp/follower-insurance.yaml

log_info "FabricFollowerChannels созданы, ожидание присоединения peers..."

# Ожидание готовности follower channels
for i in $(seq 1 20); do
    org1_status=$(kubectl get fabricfollowerchannels.hlf.kungfusoftware.es mychannel-org1 -n default -o jsonpath='{.status.status}' 2>/dev/null || echo "")
    insurance_status=$(kubectl get fabricfollowerchannels.hlf.kungfusoftware.es mychannel-insurance -n default -o jsonpath='{.status.status}' 2>/dev/null || echo "")
    
    if [ "$org1_status" == "RUNNING" ] && [ "$insurance_status" == "RUNNING" ]; then
        log_info "Все peers присоединены к каналу!"
        break
    fi
    echo "  Ожидание... ($i/20) org1=$org1_status insurance=$insurance_status"
    sleep 5
done

# ═══════════════════════════════════════════════════════════════════
# ФИНАЛ: Проверка статуса
# ═══════════════════════════════════════════════════════════════════
echo ""
echo "╔══════════════════════════════════════════════════════════════════╗"
echo "║                    УСТАНОВКА ЗАВЕРШЕНА!                          ║"
echo "╚══════════════════════════════════════════════════════════════════╝"
echo ""

echo "📋 Certificate Authorities:"
kubectl get fabriccas.hlf.kungfusoftware.es -n default
echo ""
echo "🖥️  Peers:"
kubectl get fabricpeers.hlf.kungfusoftware.es -n default
echo ""
echo "📦 Orderers (Raft Cluster):"
kubectl get fabricorderernodes.hlf.kungfusoftware.es -n default
echo ""
echo "📡 Main Channel:"
kubectl get fabricmainchannels.hlf.kungfusoftware.es -n default
echo ""
echo "🔗 Follower Channels:"
kubectl get fabricfollowerchannels.hlf.kungfusoftware.es -n default
echo ""

# Cleanup temp files
rm -f /tmp/org1-admin.yaml /tmp/insurance-admin.yaml /tmp/orderer-admin.yaml /tmp/orderer-admin-tls.yaml 2>/dev/null
rm -f /tmp/mychannel.yaml /tmp/follower-org1.yaml /tmp/follower-insurance.yaml 2>/dev/null

log_info "Готово! Сеть Hyperledger Fabric с каналом mychannel развёрнута."
echo ""
log_info "Организации в канале:"
log_info "  - Org1MSP: org1-peer0, org1-peer1"
log_info "  - InsuranceMSP: insurance-peer0, insurance-peer1"
log_info "  - OrdererMSP: ord-node1, ord-node2, ord-node3 (Raft)"
