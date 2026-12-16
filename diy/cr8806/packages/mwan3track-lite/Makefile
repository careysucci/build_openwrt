include $(TOPDIR)/rules.mk

PKG_NAME:=mwan3track-lite
PKG_VERSION:=2.12.0
PKG_RELEASE:=2
PKG_LICENSE:=GPL-2.0
PKG_MAINTAINER:=Wy.House

include $(INCLUDE_DIR)/package.mk

define Package/mwan3track-lite
  SECTION:=net
  CATEGORY:=Network
  SUBMENU:=Routing and Redirection
  TITLE:=Native mwan3 interface reachability tracker without policy routing
  DEPENDS:=+ip +jshn +ubus +jsonfilter
endef

define Package/mwan3track-lite/description
  Reuses the mwan3track state machine, interface/source socket binding and
  netifd hotplug events. No mwan3 routing, firewall, ipset or rtmon parts
  are installed.
endef

define Package/mwan3track-lite/conffiles
/etc/config/mwan3track
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/sockopt_wrap.c $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(TARGET_CC) $(CFLAGS) $(LDFLAGS) $(FPIC) \
		-shared \
		-o $(PKG_BUILD_DIR)/libwrap_mwan3track_sockopt.so.1.0 \
		$(if $(CONFIG_IPV6),-DCONFIG_IPV6) \
		$(PKG_BUILD_DIR)/sockopt_wrap.c \
		-ldl
endef

define Package/mwan3track-lite/install
	$(CP) ./files/* $(1)/
	$(INSTALL_DIR) $(1)/lib/mwan3track
	$(INSTALL_DATA) $(PKG_BUILD_DIR)/libwrap_mwan3track_sockopt.so.1.0 \
		$(1)/lib/mwan3track/
endef

$(eval $(call BuildPackage,mwan3track-lite))
