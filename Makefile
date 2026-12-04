.PHONY: ping syntax preflight install upgrade uninstall legacy-uninstall local-dns

ANSIBLE_OPTS ?= --ask-become-pass
INVENTORY ?= inventory.yaml
PLAYBOOKS := playbook/preflight.yml playbook/install.yml playbook/upgrade.yml playbook/remove.yml playbook/legacy-remove.yml playbook/local-dns.yml
CONFIRM_DESTROY ?=

ping:
	ansible k3s_cluster -m ping -i $(INVENTORY)

syntax:
	ansible-playbook --syntax-check -i $(INVENTORY) $(PLAYBOOKS)

preflight:
	ansible-playbook -i $(INVENTORY) playbook/preflight.yml

install:
	ansible-playbook $(ANSIBLE_OPTS) -i $(INVENTORY) playbook/install.yml

upgrade:
	ansible-playbook $(ANSIBLE_OPTS) -i $(INVENTORY) playbook/upgrade.yml

local-dns:
	ansible-playbook $(ANSIBLE_OPTS) -i $(INVENTORY) playbook/local-dns.yml

uninstall:
	@if [ "$(CONFIRM_DESTROY)" != "destroy-k3s" ]; then \
		echo "Refusing to remove K3s. Use CONFIRM_DESTROY=destroy-k3s after verifying backups."; \
		exit 1; \
	fi
	ansible-playbook $(ANSIBLE_OPTS) -i $(INVENTORY) playbook/remove.yml \
		-e confirm_destroy=$(CONFIRM_DESTROY)

legacy-uninstall:
	@if [ "$(CONFIRM_DESTROY)" != "destroy-k3s" ]; then \
		echo "Refusing to remove legacy K3s. Use CONFIRM_DESTROY=destroy-k3s after verifying backups."; \
		exit 1; \
	fi
	ansible-playbook $(ANSIBLE_OPTS) -i $(INVENTORY) playbook/legacy-remove.yml \
		-e confirm_destroy=$(CONFIRM_DESTROY)
