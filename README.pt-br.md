[Read in English](README.md)

# Ansible DevStation

Este repositório contém playbooks e roles do Ansible para automatizar o provisionamento de um ambiente de desenvolvimento Fedora Server. Ele configura ferramentas essenciais, um ambiente Kubernetes (Minikube) e prepara o sistema para um fluxo de trabalho produtivo.

## 🚀 Começando

### Pré-requisitos

- **SO**: Fedora Server ou Workstation.
- **Ansible**: Deve estar instalado na máquina que executará o playbook.

### Instalação

1. Clone o repositório:
   ```bash
   git clone https://github.com/actiago/ansible-devstation.git
   cd ansible-devstation
   ```

2. Execute o playbook de configuração:
   ```bash
   ansible-playbook playbooks/setup.yml -K
   ```
   > A flag `-K` solicita a senha de sudo, que é necessária para instalações de pacotes e configurações do sistema.

## 🛠 Funcionalidades & Roles

O playbook inclui as seguintes roles:

### `packages`
Instala um conjunto abrangente de ferramentas de desenvolvimento e utilitários, incluindo:
- **Core**: `git`, `curl`, `make`, `tree`
- **Editores & Shell**: `neovim`, `zsh`, `tmux`
- **Rede**: `nmap`, `mtr`, `iftop`, `whois`
- **Segurança**: `fail2ban`, `gopass`, `keepassxc`
- **Containerização**: `podman`
- **Python**: `python3-pip`

### `minikube`
Configura um cluster Kubernetes local usando Minikube com o driver Podman e runtime CRI-O.
- Adiciona repositórios do Kubernetes.
- Instala `kubectl`, `cri-o` e `minikube`.
- Configura o Minikube para execução rootless (se habilitado).

### `dotfiles`
Gerencia os arquivos de configuração do usuário a partir do repositório externo [actiago/dotfiles](https://github.com/actiago/dotfiles) usando GNU Stow.
- Clona o repositório externo de dotfiles para `~/.dotfiles`.
- Executa o script `install.sh` do repositório, que cria symlinks para as configurações de `bash`, `git`, `nvim`, `tmux`, `vim`, `zsh` e `alacritty`.
- Faz backup automático de arquivos existentes antes de criar os symlinks.
- Configurável através das variáveis `dotfiles_repo`, `dotfiles_version` e `dotfiles_dest`.

## 💡 Dicas de Uso

### Usando Tags
Você pode executar partes específicas do provisionamento usando tags do Ansible. Por exemplo, para atualizar e instalar apenas pacotes:

```bash
ansible-playbook playbooks/setup.yml --tag packages -K -vvv
```

Tags disponíveis correspondem aos nomes das roles: `packages`, `minikube`, `dotfiles`.

## 📝 ToDo

- [ ] Adicionar role para instalação de pacotes pip (evitando `become: true`).
