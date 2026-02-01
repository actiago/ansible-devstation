[Leia em Português](README.pt-br.md)

# Ansible DevStation

This repository contains Ansible playbooks and roles to automate the provisioning of a Fedora Server development environment. It sets up essential tools, a Kubernetes environment (Minikube), and prepares the system for a productive workflow.

## 🚀 Getting Started

### Prerequisites

- **OS**: Fedora Server or Workstation.
- **Ansible**: Must be installed on the machine running the playbook.

### Installation

1. Clone the repository:
   ```bash
   git clone https://github.com/actiago/ansible-devstation.git
   cd ansible-devstation
   ```

2. Run the setup playbook:
   ```bash
   ansible-playbook playbooks/setup.yml -K
   ```
   > The `-K` flag prompts for the sudo password, which is required for package installations and system configurations.

## 🛠 Features & Roles

The playbook includes the following roles:

### `packages`
Installs a comprehensive set of development tools and utilities, including:
- **Core**: `git`, `curl`, `make`, `tree`
- **Editors & Shell**: `neovim`, `zsh`, `tmux`
- **Networking**: `nmap`, `mtr`, `iftop`, `whois`
- **Security**: `fail2ban`, `gopass`, `keepassxc`
- **Containerization**: `podman`
- **Python**: `python3-pip`

### `minikube`
Sets up a local Kubernetes cluster using Minikube with the Podman driver and CRI-O runtime.
- Adds Kubernetes repositories.
- Installs `kubectl`, `cri-o`, and `minikube`.
- Configures Minikube for rootless execution (if enabled).

### `dotfiles`
*Currently a placeholder.* Intended for managing user configuration files.

## 💡 Usage Tips

### Using Tags
You can run specific parts of the provisioning using Ansible tags. For example, to only update and install packages:

```bash
ansible-playbook playbooks/setup.yml --tag packages -K -vvv
```

Available tags correspond to the role names: `packages`, `minikube`, `dotfiles`.

## 📝 ToDo

- [ ] Add `dotfiles` role implementation.
- [ ] Add role for pip package installation (avoiding `become: true`).
