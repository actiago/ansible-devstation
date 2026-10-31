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

   Em sistemas baseados em Debian/Ubuntu (incluindo derivados como Zorin OS, Linux Mint e Pop!_OS), use o playbook do APT:
   ```bash
   ansible-playbook playbooks/setup-debian.yml -K
   ```

## 🔐 Root vs. não-root

Cada playbook roda **dois plays**:

1. **Play de sistema** (`become: true`) — pacotes, repositórios e serviços: `packages_fedora`/`packages_debian`, `minikube`, `tailscale`.
2. **Play de usuário** (`become: false`) — tudo que escreve no home ou no crontab do usuário: `dotfiles`, `podman_prune`.

A divisão não é cosmética: `ansible_env.HOME` vem dos facts **daquele play**. Num play com `become: true` os facts são coletados como root, então `ansible_env.HOME` é `/root` — e uma task com `become: false` continua montando caminhos como `/root/.dotfiles`, falhando com `Permission denied: b'/root'`. Coletar os facts novamente num play não-root resolve, e cada role de usuário valida que não está rodando como root.

Regras práticas:

- Roles de usuário ficam num play com `become: false` e devem validar `ansible_facts['user_id'] != 'root'`.
- Quando root precisa escrever no home de um usuário, use os parâmetros de dono do módulo (`owner:`/`group:`) ou `ansible.builtin.cron` com `user:`, em vez de alternar `become` no meio da role.
- As tags atravessam os dois plays, então `--tag packages`, `--tag dotfiles` e `--tag podman_prune` continuam funcionando.

## 🛠 Funcionalidades & Roles

O playbook inclui as seguintes roles:

### `packages_fedora`
Instala um conjunto abrangente de ferramentas de desenvolvimento e utilitários, incluindo:
- **Core**: `git`, `curl`, `make`, `tree`
- **Editores & Shell**: `neovim`, `zsh`, `tmux`
- **Rede**: `nmap`, `mtr`, `iftop`, `whois`
- **Segurança**: `fail2ban`, `gopass`, `keepassxc`
- **Containerização**: `podman`
- **Python**: `python3-pip`

### `packages_debian`
Equivalente da role `packages_fedora` para Debian/Ubuntu e derivados (detectado por `pkg_mgr == apt`).
- Instala o mesmo conjunto de ferramentas com os nomes do APT (`golang-go`, `gnupg`, `img2pdf`, `mtr-tiny`, ...).
- Inclui `buildah` e `cron`, necessários para a role `podman_prune`.
- Configurável por `packages_debian_extra_packages`, `packages_debian_desktop_packages` e `packages_debian_install_recommends`.
- `awscli2` não tem equivalente no APT: use o instalador oficial da AWS (v2).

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

### `podman_prune`
Instala um script de limpeza periódica do Podman e o agenda no crontab do usuário (rootless).
- Remove containers parados há mais de 24h e imagens sem uso criadas há mais de 30 dias.
- Limpa o cache de build; nunca toca em imagens em uso (`podman rmi` sem `-f`).
- Volumes e redes só são limpos quando habilitados (padrão: desligado).
- Configurável pelas variáveis `podman_prune_*` (retenção, agendamento, `--volumes`, timeout).
- Oferece `podman-prune.sh --doctor` para diagnosticar o Podman quando algo falha.

### `tailscale`
Instala a Tailscale a partir do repositório oficial (o pacote da distro costuma estar desatualizado), tanto no Fedora quanto no Debian/Ubuntu.
- Detecta a variante do repositório e o codename; em derivados usa o campo `UBUNTU_CODENAME` (funciona no Zorin OS, Mint, Pop!_OS).
- Adiciona a chave GPG e o repositório, instala o `tailscale` e habilita o `tailscaled`.
- Login automático opcional: defina `tailscale_authkey` (executa `tailscale up` com `no_log`).

## 💡 Dicas de Uso

### Usando Tags
Você pode executar partes específicas do provisionamento usando tags do Ansible. Por exemplo, para atualizar e instalar apenas pacotes:

```bash
ansible-playbook playbooks/setup.yml --tag packages -K -vvv
```

As roles de pacotes seguem a família da distro: `packages_fedora` (dnf) e `packages_debian` (apt). Nos playbooks ambas usam a tag `packages`, então `--tag packages` funciona nos dois caminhos. Demais tags: `minikube`, `dotfiles`, `podman_prune`, `tailscale`.

## 📝 ToDo

- [ ] Adicionar role para instalação de pacotes pip (evitando `become: true`).
