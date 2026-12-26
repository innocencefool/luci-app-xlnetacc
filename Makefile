include $(TOPDIR)/rules.mk

PKG_NAME:=luci-app-xlnetacc
PKG_VERSION:=2.0.1
PKG_RELEASE:=1

PKG_LICENSE:=GPL-2.0-only
PKG_LICENSE_FILES:=LICENSE
PKG_MAINTAINER:=Sense <sensec@gmail.com>
PKG_URL:=https://github.com/sensec/luci-app-xlnetacc

include $(INCLUDE_DIR)/package.mk

define Package/$(PKG_NAME)
	SECTION:=luci
	CATEGORY:=LuCI
	SUBMENU:=3. Applications
	TITLE:=LuCI Support for XLNetAcc (Xunlei Kuaoniao)
	PKGARCH:=all
	DEPENDS:=+luci-base +curl +ucode-mod-fs +ucode-mod-digest +rpcd-mod-ucode
endef

define Package/$(PKG_NAME)/description
 LuCI application for Xunlei Kuaoniao (XLNetAcc) broadband speed-up.
 It uses the current speedup.xunlei.com API, OAuth/PKCE and the one-hour
 speed-up lease, and provides a modern client-side LuCI view for OpenWrt
 25.12 and later (apk and opkg builds).
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
endef

define Build/Configure
endef

define Build/Compile
endef

define Package/$(PKG_NAME)/conffiles
/etc/config/xlnetacc
endef

define Package/$(PKG_NAME)/postinst
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	rm -f /tmp/luci-indexcache.*
	rm -rf /tmp/luci-modulecache/
	/etc/init.d/rpcd reload 2>/dev/null
	[ -x /etc/init.d/xlnetacc ] && /etc/init.d/xlnetacc restart >/dev/null 2>&1
}
exit 0
endef

define Package/$(PKG_NAME)/prerm
#!/bin/sh
[ -n "$${IPKG_INSTROOT}" ] || {
	[ -x /etc/init.d/xlnetacc ] && /etc/init.d/xlnetacc stop >/dev/null 2>&1
}
exit 0
endef

define Package/$(PKG_NAME)/install
	$(INSTALL_DIR) $(1)/usr/bin
	$(INSTALL_BIN) ./files/root/usr/bin/xlnetacc $(1)/usr/bin/xlnetacc
	$(INSTALL_BIN) ./files/root/usr/bin/xlnetacc.sh $(1)/usr/bin/xlnetacc.sh

	$(INSTALL_DIR) $(1)/usr/share/ucode/xlnetacc
	$(INSTALL_DATA) ./files/ucode/xlnetacc/*.uc $(1)/usr/share/ucode/xlnetacc/

	$(INSTALL_DIR) $(1)/usr/share/rpcd/ucode
	$(INSTALL_BIN) ./files/root/usr/share/rpcd/ucode/xlnetacc.uc $(1)/usr/share/rpcd/ucode/xlnetacc.uc

	$(INSTALL_DIR) $(1)/usr/share/rpcd/acl.d
	$(INSTALL_DATA) ./files/root/usr/share/rpcd/acl.d/luci-app-xlnetacc.json $(1)/usr/share/rpcd/acl.d/luci-app-xlnetacc.json

	$(INSTALL_DIR) $(1)/usr/share/luci/menu.d
	$(INSTALL_DATA) ./files/root/usr/share/luci/menu.d/luci-app-xlnetacc.json $(1)/usr/share/luci/menu.d/luci-app-xlnetacc.json

	$(INSTALL_DIR) $(1)/www/luci-static/resources/view/xlnetacc
	$(INSTALL_DATA) ./files/htdocs/luci-static/resources/view/xlnetacc/main.js $(1)/www/luci-static/resources/view/xlnetacc/main.js

	$(INSTALL_DIR) $(1)/usr/lib/lua/luci/i18n
	$(INSTALL_DATA) ./files/root/usr/lib/lua/luci/i18n/xlnetacc.zh-cn.lmo $(1)/usr/lib/lua/luci/i18n/xlnetacc.zh-cn.lmo

	$(INSTALL_DIR) $(1)/etc/init.d
	$(INSTALL_BIN) ./files/root/etc/init.d/xlnetacc $(1)/etc/init.d/xlnetacc

	$(INSTALL_DIR) $(1)/etc/hotplug.d/iface
	$(INSTALL_BIN) ./files/root/etc/hotplug.d/iface/95-xlnetacc $(1)/etc/hotplug.d/iface/95-xlnetacc

	$(INSTALL_DIR) $(1)/etc/config
	$(INSTALL_CONF) ./files/root/etc/config/xlnetacc $(1)/etc/config/xlnetacc
endef

$(eval $(call BuildPackage,$(PKG_NAME)))
