SDK ?= iphoneos
SDK_PATH ?= $(shell xcrun --sdk $(SDK) --show-sdk-path)
CC ?= xcrun --sdk $(SDK) clang
LDID ?= $(shell which ldid || echo ldid)

ARCH := arm64
MIN_IOS := 16.0

EXTRA_CFLAGS ?=
EXTRA_LDFLAGS ?=

COMMON_CFLAGS := -target $(ARCH)-apple-ios$(MIN_IOS) \
	-isysroot $(SDK_PATH) \
	-fobjc-arc \
	-O2 \
	-Wall -Wextra -Wno-unused-parameter -Wno-deprecated-declarations -Wno-nullability-completeness \
	-IShared \
	$(EXTRA_CFLAGS)

BUILD_DIR := build
APP_BUNDLE := $(BUILD_DIR)/Payload/AiOS.app
TIPA_OUT := $(BUILD_DIR)/AiOS.tipa

SHARED_SRCS := Shared/AiOSConfig.m Shared/AiOSPrivateAPIs.m

DAEMON_SRCS := $(SHARED_SRCS) \
	AiOSDaemon/AiOSScreenCapture.m \
	AiOSDaemon/AiOSVisionOCR.m \
	AiOSDaemon/AiOSHIDInput.m \
	AiOSDaemon/AiOSAccessibilityEngine.m \
	AiOSDaemon/AiOSFlowRunner.m \
	AiOSDaemon/AiOSAppControl.m \
	AiOSDaemon/AiOSDataEngine.m \
	AiOSDaemon/AiOSRemoteController.m \
	AiOSDaemon/AiOSHTTPServer.m \
	AiOSDaemon/main.m

APP_SRCS := $(SHARED_SRCS) \
	AiOSApp/AiOSDaemonLauncher.m \
	AiOSApp/AiOSAppRemoteFallback.m \
	AiOSApp/AiOSDashboardViewController.m \
	AiOSApp/AiOSRemoteViewController.m \
	AiOSApp/AppDelegate.m \
	AiOSApp/main.m

DAEMON_FRAMEWORKS := -framework Foundation \
	-framework Security \
	-framework UIKit \
	-framework CoreGraphics \
	-framework CoreBluetooth \
	-framework ImageIO \
	-framework IOSurface \
	-framework QuartzCore \
	-framework Vision \
	-framework CoreMedia \
	-framework CoreVideo \
	-framework UserNotifications \
	-framework UniformTypeIdentifiers \
	-framework Photos \
	-lsqlite3

APP_FRAMEWORKS := -framework Foundation \
	-framework Security \
	-framework UIKit \
	-framework CoreBluetooth \
	-framework AVFoundation \
	-framework UserNotifications \
	-framework QuartzCore

.PHONY: all clean daemon app bundle tipa

all: tipa

$(BUILD_DIR):
	mkdir -p $(APP_BUNDLE)

daemon: $(BUILD_DIR)
	$(CC) $(COMMON_CFLAGS) -IAiOSDaemon $(DAEMON_SRCS) $(DAEMON_FRAMEWORKS) $(EXTRA_LDFLAGS) -o $(APP_BUNDLE)/aios-daemon
	$(LDID) -Sentitlements/daemon.entitlements $(APP_BUNDLE)/aios-daemon

app: $(BUILD_DIR)
	$(CC) $(COMMON_CFLAGS) -IAiOSApp $(APP_SRCS) $(APP_FRAMEWORKS) $(EXTRA_LDFLAGS) -o $(APP_BUNDLE)/AiOS
	$(LDID) -Sentitlements/app.entitlements $(APP_BUNDLE)/AiOS

bundle: daemon app
	cp AiOSApp/Info.plist $(APP_BUNDLE)/Info.plist
	python3 scripts/gen_icon.py $(APP_BUNDLE)/AppIcon60x60@2x.png $(APP_BUNDLE)/AppIcon60x60@3x.png
	chmod +x $(APP_BUNDLE)/AiOS $(APP_BUNDLE)/aios-daemon

tipa: bundle
	cd $(BUILD_DIR) && rm -f AiOS.tipa && zip -r -9 AiOS.tipa Payload

clean:
	rm -rf $(BUILD_DIR)
