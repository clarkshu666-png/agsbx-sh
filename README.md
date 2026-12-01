# agsbx-sh

将 **`yonggekkk/argosbx`**（Xray + Sing-box + Cloudflared 三内核、15 种协议、无交互环境变量、非 root/容器支持）与 **`yonggekkk/sing-box-yg`**（五合一交互管理菜单、VMess-TLS 开关、Hysteria2 端口跳跃、域名分流、本地 HTTP 订阅、TG 推送、ACME/BBR）合并为单一脚本 [`agsbx-sh.sh`](agsbx-sh.sh)。

---

## 快速开始

### 1. 交互菜单模式（类似五合一 `sb`）
```bash
bash agsbx-sh.sh
```
首次安装后会自动注册快捷命令 **`sbx`**，之后随时输入 `sbx` 即可呼出菜单。

### 2. 无交互一键安装模式（兼容 `argosbx`）
* **一键全开所有可用协议（推荐大内存 VPS）**：
  ```bash
  preset=all bash agsbx-sh.sh
  ```
* **一键安装精选推荐组合**（`VLESS-Reality` + `XHTTP-Reality` + `XHTTP-TLS` + `XHTTP-Argo` + `VMess` + `Hy2` + `TUIC` + `AnyTLS` + `Any-Reality`）：
  ```bash
  preset=rec bash agsbx-sh.sh
  ```
* **一键安装五合一经典组合**：
  ```bash
  preset=yg5 bash agsbx-sh.sh
  ```
* **自定义组合指定端口（完全兼容 `argosbx` 变量风格）**：
  ```bash
  vlpt= xcpt= vxpt= argo=vxpt warp=sx sub=1 bash agsbx-sh.sh
  ```

---

## 支持的全部 15 种协议

| 变量 | 协议名称 | 运行内核 | 说明 |
| :--- | :--- | :--- | :--- |
| `vlpt` | `VLESS-TCP-Reality-Vision` | Xray | 默认伪装 `apple.com`，支持 `vl_enc` 抗量子加密开关 |
| `xhpt` | `VLESS-XHTTP-Reality-Vision` | Xray | Reality + XHTTP 传输 |
| `vxpt` | `VLESS-XHTTP` | Xray | 无 TLS，支持绑定 `argo=vxpt` 或 CDN 回源 |
| `xupt` | `VLESS-XHTTP-TLS (H3 UDP)` | Xray | QUIC/HTTP3 传输 |
| `xcpt` | `VLESS-XHTTP-TLS (H2/HTTP1.1)` | Xray | TLS + XHTTP，有域名证书时直连/CDN 极佳 |
| `vwpt` | `VLESS-WS` | Xray | 无 TLS，支持绑定 `argo=vwpt` |
| `vmpt` | `VMess-WS(TLS)` | Sing-box | 支持 `vm_tls=true/false` 切换；关闭 TLS 时可走 `argo=vmpt` |
| `hypt` | `Hysteria2` | Sing-box | 支持 `hyjpt` 端口跳跃 |
| `tupt` | `TUIC-v5` | Sing-box | BBR 拥塞控制 + H3 ALPN |
| `anpt` | `AnyTLS` | Sing-box | 需新版 Sing-box 客户端 |
| `arpt` | `Any-Reality` | Sing-box | AnyTLS + Reality |
| `sspt` | `Shadowsocks-2022` | Sing-box | `2022-blake3-aes-128-gcm` |
| `snpt` | `Snell-V6` | Sing-box | 输出 Throne / Shadowrocket 链接 |
| `nvpt` | `NaiveProxy` | Sing-box | 需提前申请 ACME 域名/IP 证书（`/root/ygkkkca` 或 `$WORK_DIR/acme`） |
| `sopt` | `Socks5` | Sing-box | 本地/前置认证 Socks5 代理 |

---

## 常用命令行子命令

* `sbx` / `sbx menu`：打开交互式管理菜单
* `sbx list`：刷新并打印全部节点链接与本地订阅地址
* `sbx res`：重启全部已启用的内核与服务
* `sbx upx` / `sbx ups` / `sbx upa`：分别更新 Xray / Sing-box / Cloudflared 内核
* `sbx del`：彻底卸载脚本、服务、定时任务与工作目录

---

## 注意事项

1. **NaiveProxy 证书要求**：`NaiveProxy`（`nvpt`）必须使用有效 ACME 域名或 IP 证书；若尚未申请证书，全协议预设会自动跳过 `nvpt`，可在菜单 `9 -> 1` 申请证书后于 `3 -> 1` 中开启。
2. **VLESS 抗量子加密 (`vl_enc`)**：默认设为 `false` 以确保兼容所有常见客户端；如需在 Xray VLESS 节点开启 `vlessenc`，可在菜单 `3 -> 4` 切换或传参 `vl_enc=true`。
3. **Argo 隧道端口冲突提示**：开启 Argo 时需确保对应后端协议（`vmpt`/`vwpt`/`vxpt`）未开启本地 TLS。
