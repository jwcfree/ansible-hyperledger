# Быстрый старт для k3s

## Шаг 1: Установка kubectl-hlf плагина

```bash
# Скачать и установить kubectl-hlf
curl -L https://github.com/kfsoftware/hlf-operator/releases/download/v1.13.0/kubectl-hlf-linux-amd64 -o kubectl-hlf
chmod +x kubectl-hlf
sudo mv kubectl-hlf /usr/local/bin/

# Проверить
kubectl hlf --help
```

## Шаг 2: Установка зависимостей

```bash
cd /home/master/Gitlab/jwcfree/ansible-hyperledger

# Установка Python библиотек для Kubernetes модулей
pip3 install --user -r requirements.txt

# Установка Ansible коллекций
ansible-galaxy collection install -r requirements.yml
```

## Шаг 3: Проверка k3s

```bash
# Убедитесь, что k3s работает
kubectl get nodes
kubectl get storageclass

# Должен быть local-path
```

## Шаг 4: Запуск установки

```bash
# Полная установка (рекомендуется для первого раза)
ansible-playbook playbook.yml

# Или без очистки (если это первая установка)
ansible-playbook playbook.yml --skip-tags cleanup
```

## Шаг 5: Проверка установки

```bash
# Проверить все компоненты
kubectl get fabriccas,fabricpeers,fabricorderernodes

# Проверить поды
kubectl get pods -n default | grep -E "(ca|peer|ord)"

# Проверить Istio
kubectl get pods -n istio-system
```

## Если что-то пошло не так

```bash
# Просмотр логов
kubectl logs -l app=hlf-ca -n default --tail=50

# Переустановка (с очисткой)
ansible-playbook playbook.yml
```

## Время установки

Ожидаемое время установки: **15-30 минут** в зависимости от скорости интернета (загрузка образов Docker).

