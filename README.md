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

   On Debian/Ubuntu-based systems (including derivatives such as Zorin OS, Linux Mint and Pop!_OS), use the APT playbook instead:
   ```bash
   ansible-playbook playbooks/setup-debian.yml -K
   ```

## 🛠 Features & Roles

The playbook includes the following roles:

### `packages_fedora`
Installs a comprehensive set of development tools and utilities, including:
- **Core**: `git`, `curl`, `make`, `tree`
- **Editors & Shell**: `neovim`, `zsh`, `tmux`
- **Networking**: `nmap`, `mtr`, `iftop`, `whois`
- **Security**: `fail2ban`, `gopass`, `keepassxc`
- **Containerization**: `podman`
- **Python**: `python3-pip`

### `packages_debian`
APT counterpart of `packages_fedora`, for Debian/Ubuntu and derivatives (detected through `pkg_mgr == apt`).
- Installs the same tool set using Debian package names (`golang-go`, `gnupg`, `img2pdf`, `mtr-tiny`, ...).
- Includes `buildah` and `cron`, required by the `podman_prune` role.
- Configurable via `packages_debian_extra_packages`, `packages_debian_desktop_packages` and `packages_debian_install_recommends`.
- `awscli2` has no APT equivalent: use AWS's official v2 installer.

### `minikube`
Sets up a local Kubernetes cluster using Minikube with the Podman driver and CRI-O runtime.
- Adds Kubernetes repositories.
- Installs `kubectl`, `cri-o`, and `minikube`.
- Configures Minikube for rootless execution (if enabled).

### `dotfiles`
Manages user configuration files from an external repository [actiago/dotfiles](https://github.com/actiago/dotfiles) using GNU Stow.
- Clones the external dotfiles repository to `~/.dotfiles`.
- Runs the repository's `install.sh` script, which creates symlinks for `bash`, `git`, `nvim`, `tmux`, `vim`, `zsh`, and `alacritty` configurations.
- Automatically backs up any existing files before creating the symlinks.
- Configurable via `dotfiles_repo`, `dotfiles_version`, and `dotfiles_dest` variables.

### `podman_prune`
Installs a periodic Podman cleanup script and schedules it in the user's crontab (rootless).
- Removes containers stopped for more than 24h and unused images older than 30 days.
- Cleans the build cache; never touches images in use (`podman rmi` without `-f`).
- Volumes and networks are only pruned when enabled (default: off).
- Configurable via `podman_prune_*` variables (retention, schedule, `--volumes`, timeout).
- Provides `podman-prune.sh --doctor` to diagnose Podman when something fails.

### `tailscale`
Installs Tailscale from the official repository (the distro package is usually outdated), on both Fedora and Debian/Ubuntu.
- Detects the archive flavour and codename; on derivatives the `UBUNTU_CODENAME` field is used (works on Zorin OS, Mint, Pop!_OS).
- Adds the GPG key and repository, installs `tailscale` and enables `tailscaled`.
- Optional automatic login: set `tailscale_authkey` (runs `tailscale up` under `no_log`).

## 💡 Usage Tips

### Using Tags
You can run specific parts of the provisioning using Ansible tags. For example, to only update and install packages:

```bash
ansible-playbook playbooks/setup.yml --tag packages -K -vvv
```

Roles follow the distro family: `packages_fedora` (dnf) and `packages_debian` (apt). In the playbooks both use the tag `packages`, so `--tag packages` works on either path. Other tags: `minikube`, `dotfiles`, `podman_prune`, `tailscale`.

## 📝 ToDo

- [ ] Add role for pip package installation (avoiding `become: true`).
