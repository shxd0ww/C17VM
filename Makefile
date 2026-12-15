.PHONY: all qemu app dmg base clean

all: qemu app dmg

qemu:
	./scripts/build-qemu.sh

app:
	./scripts/build-app.sh

dmg:
	./scripts/make-dmg.sh

base:
	./scripts/fetch-base.sh

clean:
	rm -rf dist qemu qemu.tar.xz
