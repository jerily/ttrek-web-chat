PREFIX ?= /usr/local
TCLSH ?= tclsh9.1
pkgdir = $(DESTDIR)$(PREFIX)/lib/ttrek-web-chat0.2.0
.PHONY: install test
install:
	install -d "$(pkgdir)"
	install -m 644 app.json pkgIndex.tcl README.md "$(pkgdir)"
	cp -R assets library sql templates "$(pkgdir)/"

test:
	TCLLIBPATH="$(CURDIR) $$TCLLIBPATH" $(TCLSH) tests/chat.test
	TCLLIBPATH="$(CURDIR) $$TCLLIBPATH" $(TCLSH) tests/rooms.test
	node --test tests/client.test.js
