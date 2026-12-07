.PHONY: test validate lint
test:
	pytest -q
validate:
	sh scripts/validate_manifests.sh
lint:
	yamllint -c .yamllint . && cd ansible && ansible-lint site.yml
