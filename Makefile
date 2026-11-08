.PHONY: build universal run test diagnostics

build:
	bash scripts/build.sh

universal:
	bash scripts/build.sh --universal

run:
	bash scripts/run.sh

test:
	bash scripts/test.sh

diagnostics: build
	build/Tryflake.app/Contents/MacOS/Tryflake --diagnostics --render-preview build/snow-preview.png
