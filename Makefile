BIN=comparer

all: build

build:
	zig build --release=fast

install: build
	cp -v ./zig-out/bin/$(BIN) /usr/local/bin/$(BIN)
	chmod +x /usr/local/bin/$(BIN)

uninstall:
	rm -vf /usr/local/bin/$(BIN)
