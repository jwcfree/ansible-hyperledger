# Hyperledger Fabric Network Manual Setup Guide

## Архитектура сети

| Компонент | Название | MSP ID | Порт |
|-----------|----------|--------|------|
| CA (Orderer) | ord-ca | OrdererMSP | 7054 |
| CA (Org1) | org1-ca | Org1MSP | 7054 |
| CA (Org2) | org2-ca | Org2MSP | 7054 |
| CA (Org3) | org3-ca | Org3MSP | 7054 |
| Orderer | ord-node1 | OrdererMSP | 7050 |
| Peer (Org1) | org1-peer0 | Org1MSP | 7051 |
| Peer (Org2) | org2-peer0 | Org2MSP | 7051 |
| Peer (Org3) | org3-peer0 | Org3MSP | 7051 |
| Channel | mychannel | - | - |

---

## Предварительные требования

Убедитесь, что установлены:
- Kubernetes cluster (kind, minikube, etc.)
- kubectl
- kubectl-hlf plugin
- Istio

---

## Шаг 1: Развёртывание базовой инфраструктуры (через Ansible)

```bash
# Запуск playbook для установки Istio, HLF Operator, CAs
ansible-playbook playbook.yml --tags "istio,hlf-operator,ca"
```

---

## Шаг 2: Создание Orderer с Admin API

```bash
# Создание Orderer с включённым Admin API
kubectl hlf ordnode create \
  --image=hyperledger/fabric-orderer \
  --version=2.5.10 \
  --storage-class=local-path \
  --enroll-id=orderer \
  --mspid=OrdererMSP \
  --enroll-pw=ordererpw \
  --capacity=2Gi \
  --name=ord-node1 \
  --ca-name=ord-ca.default \
  --ca-port=7054 \
  --admin-hosts=ord-node1-admin.default

# Проверка статуса
kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node1 -o wide
```

---

## Шаг 3: Создание Peers для всех организаций

### Org1 Peer (создаётся через Ansible)
```bash
ansible-playbook playbook.yml --tags peer
```

### Org2 CA и Peer
```bash
# Создание CA для Org2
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

# Ожидание запуска CA
sleep 40

# Port-forward для org2-ca
kubectl port-forward svc/org2-ca 7056:7054 -n default &

# Регистрация peer identity
kubectl hlf ca register --name=org2-ca --namespace=default \
  --user=peer --secret=peerpw --type=peer \
  --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org2MSP \
  --ca-url="https://localhost:7056"

# Регистрация admin identity
kubectl hlf ca register --name=org2-ca --namespace=default \
  --user=org2-admin --secret=org2adminpw --type=admin \
  --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org2MSP \
  --ca-url="https://localhost:7056"

# Создание Peer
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
```

### Org3 CA и Peer
```bash
# Создание CA для Org3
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

# Ожидание запуска CA
sleep 40

# Port-forward для org3-ca
kubectl port-forward svc/org3-ca 7057:7054 -n default &

# Регистрация peer identity
kubectl hlf ca register --name=org3-ca --namespace=default \
  --user=peer --secret=peerpw --type=peer \
  --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org3MSP \
  --ca-url="https://localhost:7057"

# Регистрация admin identity
kubectl hlf ca register --name=org3-ca --namespace=default \
  --user=org3-admin --secret=org3adminpw --type=admin \
  --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org3MSP \
  --ca-url="https://localhost:7057"

# Создание Peer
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
```

---

## Шаг 4: Enroll Admin идентичностей и создание секретов

```bash
# Port-forward для всех CA
kubectl port-forward svc/org1-ca 7054:7054 -n default &
kubectl port-forward svc/ord-ca 7055:7054 -n default &
kubectl port-forward svc/org2-ca 7056:7054 -n default &
kubectl port-forward svc/org3-ca 7057:7054 -n default &

# === Org1 Admin ===
kubectl hlf ca register --name=org1-ca --namespace=default \
  --user=org1-admin --secret=org1adminpw --type=admin \
  --enroll-id=enroll --enroll-secret=enrollpw --mspid=Org1MSP \
  --ca-url="https://localhost:7054"

kubectl hlf ca enroll --name=org1-ca --namespace=default \
  --user=org1-admin --secret=org1adminpw --mspid=Org1MSP \
  --ca-url="https://localhost:7054" \
  --output=/tmp/org1-admin.yaml

kubectl create secret generic org1-admin-secret \
  --from-file=user.yaml=/tmp/org1-admin.yaml -n default

# === Orderer Admin ===
kubectl hlf ca register --name=ord-ca --namespace=default \
  --user=orderer-admin --secret=ordereradminpw --type=admin \
  --enroll-id=enroll --enroll-secret=enrollpw --mspid=OrdererMSP \
  --ca-url="https://localhost:7055"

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
  --from-file=user.yaml=/tmp/orderer-admin.yaml -n default
kubectl create secret generic orderer-admin-tls-secret \
  --from-file=user.yaml=/tmp/orderer-admin-tls.yaml -n default

# === Org2 Admin ===
kubectl hlf ca enroll --name=org2-ca --namespace=default \
  --user=org2-admin --secret=org2adminpw --mspid=Org2MSP \
  --ca-url="https://localhost:7056" \
  --output=/tmp/org2-admin.yaml

kubectl create secret generic org2-admin-secret \
  --from-file=user.yaml=/tmp/org2-admin.yaml -n default

# === Org3 Admin ===
kubectl hlf ca enroll --name=org3-ca --namespace=default \
  --user=org3-admin --secret=org3adminpw --mspid=Org3MSP \
  --ca-url="https://localhost:7057" \
  --output=/tmp/org3-admin.yaml

kubectl create secret generic org3-admin-secret \
  --from-file=user.yaml=/tmp/org3-admin.yaml -n default
```

---

## Шаг 5: Обновление CoreDNS для Admin API

```bash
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
```

---

## Шаг 6: Создание Channel (FabricMainChannel)

Создайте файл `mychannel.yaml`:

```yaml
apiVersion: hlf.kungfusoftware.es/v1alpha1
kind: FabricMainChannel
metadata:
  name: mychannel
spec:
  name: mychannel
  adminOrdererOrganizations:
    - mspID: OrdererMSP
  adminPeerOrganizations:
    - mspID: Org1MSP
    - mspID: Org2MSP
    - mspID: Org3MSP
  identities:
    OrdererMSP:
      secretKey: user.yaml
      secretName: orderer-admin-secret
      secretNamespace: default
    OrdererMSP-tls:
      secretKey: user.yaml
      secretName: orderer-admin-tls-secret
      secretNamespace: default
    Org1MSP:
      secretKey: user.yaml
      secretName: org1-admin-secret
      secretNamespace: default
    Org2MSP:
      secretKey: user.yaml
      secretName: org2-admin-secret
      secretNamespace: default
    Org3MSP:
      secretKey: user.yaml
      secretName: org3-admin-secret
      secretNamespace: default
  peerOrganizations:
    - mspID: Org1MSP
      caName: org1-ca
      caNamespace: default
    - mspID: Org2MSP
      caName: org2-ca
      caNamespace: default
    - mspID: Org3MSP
      caName: org3-ca
      caNamespace: default
  ordererOrganizations:
    - mspID: OrdererMSP
      caName: ord-ca
      caNamespace: default
      ordererEndpoints:
        - ord-node1.default:7050
      orderersToJoin:
        - name: ord-node1
          namespace: default
      externalOrderersToJoin: []
  externalOrdererOrganizations: []
  externalPeerOrganizations: []
  orderers:
    - host: ord-node1.default
      port: 7050
      tlsCert: |
        # Вставьте TLS сертификат orderer:
        # kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node1 -o jsonpath='{.status.tlsCert}'
  channelConfig:
    capabilities:
      - V2_0
    policies:
      Readers:
        type: ImplicitMeta
        rule: ANY Readers
        modPolicy: Admins
      Writers:
        type: ImplicitMeta
        rule: ANY Writers
        modPolicy: Admins
      Admins:
        type: ImplicitMeta
        rule: MAJORITY Admins
        modPolicy: Admins
    application:
      capabilities:
        - V2_0
      policies:
        Readers:
          type: ImplicitMeta
          rule: ANY Readers
          modPolicy: Admins
        Writers:
          type: ImplicitMeta
          rule: ANY Writers
          modPolicy: Admins
        Admins:
          type: ImplicitMeta
          rule: MAJORITY Admins
          modPolicy: Admins
        LifecycleEndorsement:
          type: ImplicitMeta
          rule: MAJORITY Endorsement
          modPolicy: Admins
        Endorsement:
          type: ImplicitMeta
          rule: MAJORITY Endorsement
          modPolicy: Admins
    orderer:
      ordererType: etcdraft
      state: STATE_NORMAL
      capabilities:
        - V2_0
      batchSize:
        maxMessageCount: 100
        absoluteMaxBytes: 1048576
        preferredMaxBytes: 524288
      batchTimeout: 2s
      etcdRaft:
        options:
          tickInterval: 500ms
          electionTick: 10
          heartbeatTick: 1
          maxInflightBlocks: 5
          snapshotIntervalSize: 16777216
      policies:
        Readers:
          type: ImplicitMeta
          rule: ANY Readers
          modPolicy: Admins
        Writers:
          type: ImplicitMeta
          rule: ANY Writers
          modPolicy: Admins
        Admins:
          type: ImplicitMeta
          rule: MAJORITY Admins
          modPolicy: Admins
        BlockValidation:
          type: ImplicitMeta
          rule: ANY Writers
          modPolicy: Admins
```

Применение:
```bash
kubectl apply -f mychannel.yaml
```

---

## Шаг 7: Присоединение Peers к каналу (FabricFollowerChannel)

### Org1 Follower Channel

```yaml
apiVersion: hlf.kungfusoftware.es/v1alpha1
kind: FabricFollowerChannel
metadata:
  name: mychannel-org1
spec:
  name: mychannel
  mspId: Org1MSP
  hlfIdentity:
    secretKey: user.yaml
    secretName: org1-admin-secret
    secretNamespace: default
  orderers:
    - url: grpcs://ord-node1.default:7050
      certificate: |
        # Вставьте TLS сертификат orderer
  peersToJoin: []
  externalPeersToJoin:
    - url: grpcs://org1-peer0.default:7051
      tlsCACert: |
        # Вставьте TLS CA сертификат org1-ca
        # kubectl get fabriccas.hlf.kungfusoftware.es org1-ca -o jsonpath='{.status.tlsca_cert}'
  anchorPeers:
    - host: org1-peer0.default
      port: 7051
```

### Org2 Follower Channel
```yaml
apiVersion: hlf.kungfusoftware.es/v1alpha1
kind: FabricFollowerChannel
metadata:
  name: mychannel-org2
spec:
  name: mychannel
  mspId: Org2MSP
  hlfIdentity:
    secretKey: user.yaml
    secretName: org2-admin-secret
    secretNamespace: default
  orderers:
    - url: grpcs://ord-node1.default:7050
      certificate: |
        # TLS cert orderer
  peersToJoin: []
  externalPeersToJoin:
    - url: grpcs://org2-peer0.default:7051
      tlsCACert: |
        # TLS CA cert org2-ca
  anchorPeers:
    - host: org2-peer0.default
      port: 7051
```

### Org3 Follower Channel
```yaml
apiVersion: hlf.kungfusoftware.es/v1alpha1
kind: FabricFollowerChannel
metadata:
  name: mychannel-org3
spec:
  name: mychannel
  mspId: Org3MSP
  hlfIdentity:
    secretKey: user.yaml
    secretName: org3-admin-secret
    secretNamespace: default
  orderers:
    - url: grpcs://ord-node1.default:7050
      certificate: |
        # TLS cert orderer
  peersToJoin: []
  externalPeersToJoin:
    - url: grpcs://org3-peer0.default:7051
      tlsCACert: |
        # TLS CA cert org3-ca
  anchorPeers:
    - host: org3-peer0.default
      port: 7051
```

---

## Полезные команды

```bash
# Проверка статуса CA
kubectl get fabriccas.hlf.kungfusoftware.es -o wide

# Проверка статуса Peers
kubectl get fabricpeers.hlf.kungfusoftware.es -o wide

# Проверка статуса Orderer
kubectl get fabricorderernodes.hlf.kungfusoftware.es -o wide

# Проверка каналов
kubectl get fabricmainchannels.hlf.kungfusoftware.es -o wide
kubectl get fabricfollowerchannels.hlf.kungfusoftware.es -o wide

# Проверка chaincode
kubectl get fabricchaincodeinstalls.hlf.kungfusoftware.es -o wide

# Проверка подов
kubectl get pods -n default

# Логи HLF Operator
kubectl logs -l app.kubernetes.io/name=hlf-operator -n default -c manager --tail=100

# Получение TLS сертификатов
kubectl get fabricorderernodes.hlf.kungfusoftware.es ord-node1 -o jsonpath='{.status.tlsCert}'
kubectl get fabriccas.hlf.kungfusoftware.es org1-ca -o jsonpath='{.status.tlsca_cert}'
```

---

## Известные ограничения

1. **Port 0 в status**: HLF Operator не всегда корректно заполняет поля `status.port`, `status.adminPort`. Это требует использования `externalPeersToJoin` вместо `peersToJoin`.

2. **Admin API**: Для создания канала через `FabricMainChannel` требуется включить admin API на orderer с помощью флага `--admin-hosts`.

3. **CoreDNS**: Для работы admin API необходимо добавить DNS rewrite правило в CoreDNS.

---

## Автор
Создано с помощью Cursor AI Assistant
Дата: 2026-01-16
