.PHONY: build release test run demo bench clean install

build:
	swift build

release:
	swift build -c release

test:
	swift test

run:
	swift run cageview

demo:
	swift run cageview demo

bench:
	swift run -c release cageview bench

inspect:
	swift run cageview inspect

clean:
	rm -rf .build dist

install: release
	cp .build/release/cageview /usr/local/bin/cageview
