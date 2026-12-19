#!/bin/bash

# 修改 ttyd 为免密自动登录
sed -i 's|/bin/login|/bin/login -f root|g' ./feeds/packages/utils/ttyd/files/ttyd.config
#修改默认主题
sed -i "s/luci-theme-bootstrap/luci-theme-$WRT_THEME/g" $(find ./feeds/luci/collections/ -type f -name "Makefile")
#修改immortalwrt.lan关联IP
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $(find ./feeds/luci/modules/luci-mod-system/ -type f -name "flash.js")
#添加编译日期标识
sed -i "s/(\(luciversion || ''\))/(\1) + (' \/ $WRT_MARK-$WRT_DATE')/g" $(find ./feeds/luci/modules/luci-mod-status/ -type f -name "10_system.js")
#把 files/etc 下的自定义配置/首次启动脚本安装进镜像（之前没有任何脚本引用它们，属于漏装）
if [ -d "$GITHUB_WORKSPACE/files/etc" ]; then
	cp -r "$GITHUB_WORKSPACE/files/etc/." ./package/base-files/files/etc/
fi
#添加wifi参数
#说明：上游 VIKINGYFY/immortalwrt 已改版 wifi-scripts：
#  - 新版 mac80211.uc 会调用 /usr/share/hostap/wifi-detect.uc 探测 phy 并填充 board.json 的 wlan 段，
#    还会读取 /etc/config/router-tool 的 defaults(wireless) 作为默认 SSID/密码预设；
#  - 新版 netifd/wireless/mac80211.sh 对纯 AP 的 radio 会校验 country 是否生效，
#    自管理的 ath11k 不认 iw reg set CN，写死 country='CN' 会卡 REGULATORY_COUNTRY_PENDING。
#所以不要再拿旧版 files/mac80211.uc 覆盖上游文件，改为写入 router-tool 预设。
WIFI_SH=$(find ./target/linux/{mediatek/filogic,qualcommax}/base-files/etc/uci-defaults/ -type f -name "*set-wireless.sh" -print -quit 2>/dev/null)
if [ -f "$WIFI_SH" ]; then
	#修改WIFI名称
	sed -i "s/BASE_SSID='.*'/BASE_SSID='$WRT_SSID'/g" $WIFI_SH
	#修改WIFI密码
	sed -i "s/BASE_WORD='.*'/BASE_WORD='$WRT_WORD'/g" $WIFI_SH
else
	#写入默认WIFI预设（上游 mac80211.uc 读取 router-tool.defaults，type 必须为 wireless）
	WIFI_PRESET="./package/base-files/files/etc/uci-defaults/99-wifi-preset"
	mkdir -p "$(dirname "$WIFI_PRESET")"
	cat > "$WIFI_PRESET" <<EOF
#!/bin/sh
uci -q batch <<'UCICFG'
set router-tool.defaults=wireless
set router-tool.defaults.ssid='$WRT_SSID'
set router-tool.defaults.key='$WRT_WORD'
commit router-tool
UCICFG
exit 0
EOF
	chmod +x "$WIFI_PRESET"
fi

CFG_FILE="./package/base-files/files/bin/config_generate"
#修改默认IP地址
sed -i "s/192\.168\.[0-9]*\.[0-9]*/$WRT_IP/g" $CFG_FILE
#修改默认主机名
sed -i "s/hostname='.*'/hostname='$WRT_NAME'/g" $CFG_FILE

#配置文件修改
echo "CONFIG_PACKAGE_luci=y" >> ./.config
echo "CONFIG_LUCI_LANG_zh_Hans=y" >> ./.config
#echo "CONFIG_PACKAGE_luci-theme-$WRT_THEME=y" >> ./.config
echo "CONFIG_PACKAGE_luci-app-$WRT_THEME-config=y" >> ./.config

#引入私有扩展配置
if [ -f "$GITHUB_WORKSPACE/Config/PRIVATE.txt" ]; then
	echo "Applying private configurations from PRIVATE.txt..."
	cat $GITHUB_WORKSPACE/Config/PRIVATE.txt >> ./.config
fi

#手动调整的插件
if [ -n "$WRT_PACKAGE" ]; then
	echo -e "$WRT_PACKAGE" >> ./.config
fi

#无WIFI配置标志
if [[ "${WRT_CONFIG,,}" == *"wifi"* && "${WRT_CONFIG,,}" == *"no"* ]]; then
	echo "WRT_WIFI=wifi-no" >> $GITHUB_ENV
fi

#高通平台调整
DTS_PATH="./target/linux/qualcommax/dts/"
if [[ "${WRT_TARGET^^}" == *"QUALCOMMAX"* ]]; then
	#取消nss相关feed
	echo "CONFIG_FEED_nss_packages=n" >> ./.config
	echo "CONFIG_FEED_sqm_scripts_nss=n" >> ./.config
	#设置NSS版本
	echo "CONFIG_NSS_FIRMWARE_VERSION_12_5=y" >> ./.config
	#其他调整
	echo "CONFIG_PACKAGE_kmod-usb-serial-qualcomm=y" >> ./.config

	#无WIFI配置调整Q6大小
	if [[ "${WRT_CONFIG,,}" == *"wifi"* && "${WRT_CONFIG,,}" == *"no"* ]]; then
		find $DTS_PATH -type f ! -iname '*nowifi*' -exec sed -i 's/ipq\(6018\|8074\).dtsi/ipq\1-nowifi.dtsi/g' {} +
		echo "qualcommax set up nowifi successfully!"
	fi
fi

# 关闭dns重定向
dhcp_file="./package/network/services/dnsmasq/files/dhcp.conf"
if [ -f "$dhcp_file" ]; then
    sed -i "s/option dns_redirect\t1/option dns_redirect\t0/g" "$dhcp_file"
fi

#亚瑟修复USB2.0日志报错问题
#上游 DTS 已变化，davidtall 的补丁只能靠 fuzz 2 打上；加幂等判断 + 失败兜底直接追加节点
DTS_RS01="./target/linux/qualcommax/dts/ipq6000-re-ss-01.dts"
if [ -f "$DTS_RS01" ] && ! grep -q '&qusb_phy_0' "$DTS_RS01"; then
	wget -qO - https://github.com/davidtall/immortalwrt/commit/ce39feb4.patch | patch -p1 --forward || {
		rm -f "$DTS_RS01.rej"
		cat >> "$DTS_RS01" <<'EOF'

&qusb_phy_0 {
	status = "okay";
};

&ssphy_0 {
	status = "okay";
};

&usb3 {
	status = "okay";
};

&qusb_phy_1 {
	status = "disabled";
};

&usb2 {
	status = "disabled";
};
EOF
	}
fi
cat "$DTS_RS01"
