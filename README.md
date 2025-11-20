# Ansible Playbook для установки Hyperledger Fabric Operator в Kubernetes

Этот проект содержит Ansible playbook для автоматизированной установки Hyperledger Fabric Operator в кластер Kubernetes.

## Структура проекта

```
ansible-hyperledger/
├── playbook.yml              # Главный playbook
├── group_vars/
│   └── all.yml              # Глобальные переменные
├── roles/
│   ├── preflight/           # Проверки системы перед установкой
│   ├── cleanup/             # Очистка существующей установки
│   ├── coredns/             # Настройка CoreDNS
│   ├── istio/               # Установка и настройка Istio
│   ├── hlf-operator/        # Установка HLF Operator
│   ├── ca/                  # Создание Certificate Authorities
│   ├── peer/                # Создание Peer узлов
│   ├── orderer/             # Создание Orderer узлов
│   └── verification/       # Проверка установки
└── requirements.yml         # Зависимости Ansible
```

## Требования

### Системные требования

- Ansible >= 2.9
- Python >= 3.6
- kubectl настроен и подключен к кластеру Kubernetes
- Helm 3.x
- Доступ к кластеру Kubernetes с правами cluster-admin

### Python зависимости

Установите необходимые Python библиотеки:

```bash
pip3 install --user -r requirements.txt
```

Или глобально:

```bash
sudo pip3 install -r requirements.txt
```

### Ansible коллекции

Установите необходимые коллекции:

```bash
ansible-galaxy collection install -r requirements.yml
```

## Конфигурация

### Переменные

Основные переменные можно настроить в `group_vars/all.yml`:

```yaml
# Kubernetes
k8s_namespace: "default"
storage_class: "local-path"

# Версии образов
peer_image: "hyperledger/fabric-peer"
peer_version: "2.5.10"
orderer_image: "hyperledger/fabric-orderer"
orderer_version: "2.5.10"
ca_image: "hyperledger/fabric-ca"
ca_version: "1.5.15"

# Istio
istio_version: "1.27.1"

# HLF Operator
hlf_operator_version: "1.13.0"
```

### Настройка CA, Peer и Orderer

Настройка экземпляров CA, Peer и Orderer находится в соответствующих ролях:

- `roles/ca/defaults/main.yml` - настройка CA
- `roles/peer/defaults/main.yml` - настройка Peer
- `roles/orderer/defaults/main.yml` - настройка Orderer

## Использование

### Полная установка

```bash
ansible-playbook playbook.yml
```

### Установка без очистки

```bash
ansible-playbook playbook.yml --skip-tags cleanup
```

### Только проверки

```bash
ansible-playbook playbook.yml --tags preflight,verification
```

### Только установка компонентов

```bash
ansible-playbook playbook.yml --tags install
```

### Установка конкретных компонентов

```bash
# Только Istio
ansible-playbook playbook.yml --tags istio

# Только HLF Operator
ansible-playbook playbook.yml --tags hlf-operator

# Только CA
ansible-playbook playbook.yml --tags ca
```

## Теги

Playbook использует следующие теги для управления выполнением:

- `preflight` - проверки системы
- `cleanup` - очистка существующей установки
- `coredns` - настройка CoreDNS
- `istio` - установка Istio
- `hlf-operator` - установка HLF Operator
- `ca` - создание Certificate Authorities
- `peer` - создание Peer узлов
- `orderer` - создание Orderer узлов
- `verification` - проверка установки
- `checks` - все проверки (preflight + verification)
- `install` - все установки (кроме cleanup)

## Что делает playbook

1. **Preflight** - проверяет:
   - Синхронизацию времени (NTP)
   - Подключение к Kubernetes
   - Наличие StorageClass

2. **Cleanup** - удаляет:
   - Существующие HLF Custom Resources
   - Istio ресурсы
   - Helm релизы
   - CRDs
   - Secrets и PVCs

3. **CoreDNS** - настраивает CoreDNS для работы с Fabric

4. **Istio** - устанавливает и настраивает:
   - Istio control plane
   - Istio Ingress Gateway
   - Fabric Gateway

5. **HLF Operator** - устанавливает HLF Operator через Helm

6. **CA** - создает Certificate Authorities:
   - org1-ca
   - ord-ca

7. **Peer** - создает Peer узлы:
   - Регистрирует peer identity
   - Создает org1-peer0

8. **Orderer** - создает Orderer узлы:
   - Регистрирует orderer identity
   - Создает ord-node1

9. **Verification** - проверяет установку всех компонентов

## Устранение неполадок

### Проверка статуса компонентов

```bash
# Проверить CA
kubectl get fabriccas

# Проверить Peers
kubectl get fabricpeers

# Проверить Orderers
kubectl get fabricorderernodes

# Проверить поды
kubectl get pods -n default | grep -E "(ca|peer|ord)"
```

### Просмотр логов

```bash
# Логи CA
kubectl logs -l app=hlf-ca -n default

# Логи Peer
kubectl logs -l app=hlf-peer -n default

# Логи Orderer
kubectl logs -l app=hlf-orderer -n default

# Логи HLF Operator
kubectl logs -l app.kubernetes.io/name=hlf-operator -n default
```

### Проблемы с сертификатами

Если возникают проблемы с сертификатами:

1. Проверьте синхронизацию времени: `timedatectl status`
2. Убедитесь, что Istio правильно установлен: `kubectl get pods -n istio-system`
3. Проверьте сертификаты CA: `kubectl get secrets -n default | grep ca`

### Повторная установка

Для полной переустановки:

```bash
ansible-playbook playbook.yml
```

Playbook автоматически выполнит очистку перед установкой.

## Дополнительные ресурсы

- [Hyperledger Fabric Documentation](https://hyperledger-fabric.readthedocs.io/)
- [HLF Operator GitHub](https://github.com/kfsoftware/hlf-operator)
- [Istio Documentation](https://istio.io/latest/docs/)

## Лицензия

Этот проект создан для внутреннего использования.

