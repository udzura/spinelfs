.PHONY: build test

build:
	spin build

test: build
	SPINEL_WORKERS=1 python3 test/integration.py
	SPINEL_WORKERS=3 python3 test/integration.py
