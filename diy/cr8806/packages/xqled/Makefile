include $(TOPDIR)/rules.mk

PKG_NAME:=xqled-xiaomi
PKG_VERSION:=1.0.0
PKG_RELEASE:=1
PKG_LICENSE:=Proprietary
PKG_MAINTAINER:=Wy.House
PKGARCH:=all

include $(INCLUDE_DIR)/package.mk

define Package/xqled-cr881x
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Xiaomi CR881x native xqled shell presentation
  DEPENDS:=+mwan3track-lite
  CONFLICTS:=xqled-cr880x
endef

define Package/xqled-cr880x
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=Xiaomi CR880x native xqled shell presentation
  DEPENDS:=+mwan3track-lite
  CONFLICTS:=xqled-cr881x
endef

define Package/xqled-cr881x/conffiles
/etc/config/xqled
/etc/config/xqled-state
endef

define Package/xqled-cr880x/conffiles
/etc/config/xqled
/etc/config/xqled-state
endef

define Build/Compile
	true
endef

define Package/xqled-cr881x/install
	$(CP) ./files/common/* $(1)/
	$(CP) ./files/cr881x/* $(1)/
endef

define Package/xqled-cr880x/install
	$(CP) ./files/common/* $(1)/
	$(CP) ./files/cr880x/* $(1)/
endef

$(eval $(call BuildPackage,xqled-cr881x))
$(eval $(call BuildPackage,xqled-cr880x))
