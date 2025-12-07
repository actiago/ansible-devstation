# ansible-devstation

**Executar**

> Exemplo utilizando o recurso de tags do Ansible

```bash
ansible-playbook playbooks/setup.yml --tag packages -K -vvv
```

ToDo
- [ ] Adicionar role dotfiles
- [ ] Adicionar role para instalação de pacotes pip (sem o uso do recurso _become_ do Ansible) 

