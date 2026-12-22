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
	build/Zaokonye.app/Contents/MacOS/Zaokonye --diagnostics --render-preview build/preview.png
