.PHONY: build universal run test pictures

build:
	bash scripts/build.sh

universal:
	bash scripts/build.sh --universal

run:
	bash scripts/run.sh

test:
	bash scripts/test.sh

# README pictures into docs/assets (the GIF needs ffmpeg)
pictures: build
	bash scripts/pictures.sh
