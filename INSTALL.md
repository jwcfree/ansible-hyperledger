# Инструкция по установке Hyperledger Fabric Operator в k3s

## Предварительные требования

### 1. Проверка k3s кластера

Убедитесь, что k3s работает и доступен:

```bash
kubectl get nodes
kubectl get storageclass
```

Должен быть доступен StorageClass `local-path` (стандартный для k3s).

### 2. Установка необходимых инструментов

#### Ansible

```bash
# Ubuntu/Debian
sudo apt update
sudo apt install -y ansible python3-pip

# Или через pip
pip3 install --user ansible
```

#### Helm 3

```bash
# Установка Helm
curl https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash

# Проверка
helm version
```

#### kubectl hlf plugin (HLF Operator CLI)

```bash
# Установка kubectl-hlf плагина
curl -L https://github.com/kfsoftware/hlf-operator/releases/download/v1.13.0/kubectl-hlf-linux-amd64 -o kubectl-hlf
chmod +x kubectl-hlf
sudo mv kubectl-hlf /usr/local/bin/

# Или добавить в PATH
export PATH=$PATH:$HOME/bin
mkdir -p $HOME/bin
mv kubectl-hlf $HOME/bin/

# Проверка
kubectl hlf --help
```

### 3. Установка зависимостей

Перейдите в директорию проекта и установите зависимости:

```bash
cd /home/master/Gitlab/jwcfree/ansible-hyperledger

# Установка Python библиотек для Kubernetes модулей
pip3 install --user -r requirements.txt

# Или глобально
sudo pip3 install -r requirements.txt

# Установка Ansible коллекций
ansible-galaxy collection install -r requirements.yml
```

## Установка

### Шаг 1: Проверка конфигурации

Убедитесь, что `~/.kube/config` настроен правильно:

```bash
kubectl config current-context
kubectl get nodes
```

### Шаг 2: Настройка переменных (опционально)

При необходимости отредактируйте `group_vars/all.yml`:

```yaml
# Для k3s обычно используется local-path
storage_class: "local-path"  # Уже настроено по умолчанию
```

### Шаг 3: Запуск playbook

#### Полная установка (с очисткой)

```bash
ansible-playbook playbook.yml
```

#### Установка без очистки (если это первая установка)

```bash
ansible-playbook playbook.yml --skip-tags cleanup
```

#### Поэтапная установка

```bash
# 1. Только проверки
ansible-playbook playbook.yml --tags preflight

# 2. Очистка (если нужно)
ansible-playbook playbook.yml --tags cleanup

# 3. Установка компонентов
ansible-playbook playbook.yml --tags coredns,istio,hlf-operator,ca,peer,orderer

# 4. Проверка
ansible-playbook playbook.yml --tags verification
```

## Проверка установки

### Проверка компонентов

```bash
# Проверить CA
kubectl get fabriccas

# Проверить Peers
kubectl get fabricpeers

# Проверить Orderers
kubectl get fabricorderernodes

# Проверить поды
kubectl get pods -n default | grep -E "(ca|peer|ord)"

# Проверить Istio
kubectl get pods -n istio-system

# Проверить HLF Operator
kubectl get pods -n default | grep hlf-operator
```

### Просмотр логов

```bash
# Логи CA
kubectl logs -l app=hlf-ca -n default --tail=50

# Логи Peer
kubectl logs -l app=hlf-peer -n default --tail=50

# Логи Orderer
kubectl logs -l app=hlf-orderer -n default --tail=50

# Логи HLF Operator
kubectl logs -l app.kubernetes.io/name=hlf-operator -n default --tail=50
```

## Устранение неполадок

### Проблема: StorageClass не найден

Если `local-path` не найден, установите local-path provisioner:

```bash
kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.24/deploy/local-path-storage.yaml
```

### Проблема: Недостаточно ресурсов

k3s может иметь ограничения по ресурсам. Убедитесь, что достаточно памяти и CPU:

```bash
# Проверить ресурсы узла
kubectl describe node
```

### Проблема: Поды не запускаются

Проверьте события:

```bash
kubectl get events -n default --sort-by='.lastTimestamp' | tail -20
kubectl describe pod <pod-name> -n default
```

### Проблема: Istio не устанавливается

Проверьте, достаточно ли ресурсов для Istio:

```bash
# Минимальные требования для Istio:
# - 2 CPU
# - 2GB RAM
```

### Проблема: Сертификаты

Если проблемы с сертификатами:

```bash
# Проверить синхронизацию времени
timedatectl status

# Если нужно, синхронизировать время
sudo timedatectl set-ntp true
```

## Доступ к компонентам

После установки компоненты будут доступны:

- **Внутренние URL (для регистрации):**
  - Org1 CA: `https://org1-ca.default.svc.cluster.local:7054`
  - Orderer CA: `https://ord-ca.default.svc.cluster.local:7054`

- **Внешние URL (через Istio Gateway):**
  - Org1 CA: `https://org1-ca.localho.st` (порт 30950)
  - Orderer CA: `https://ord-ca.localho.st` (порт 30950)

Для доступа к внешним URL нужно настроить `/etc/hosts`:

```bash
# Добавить в /etc/hosts
127.0.0.1 org1-ca.localho.st
127.0.0.1 ord-ca.localho.st
```

## Следующие шаги

После успешной установки:

1. Создайте канал (channel) для подключения peer и orderer
2. Разверните chaincode
3. Протестируйте транзакции

## Полезные команды

```bash
# Получить статус всех компонентов
kubectl get fabriccas,fabricpeers,fabricorderernodes

# Удалить все компоненты (для переустановки)
ansible-playbook playbook.yml --tags cleanup

# Перезапустить компонент
kubectl delete pod <pod-name> -n default

# Просмотр всех ресурсов в namespace
kubectl get all -n default
```

