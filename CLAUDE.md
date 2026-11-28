# CLAUDE.md

个人用的 iroh 中继，fork 自 baocode-dev/relay（MIT，remote 名 `upstream`），部署在只有 IP 的 VPS 上，给自己的 Rust、Flutter 多端项目用。

## 结构

- `src/main.rs`：程序入口。`--config <file>`、`--dev`，以及子命令 `cert <ip>`（生成自签证书，本 fork 新增）
- `src/lib.rs`：`Relay::spawn`，启动 iroh-relay，定时重读准入规则和限速
- `src/access.rs`：准入（封禁名单 → 白名单 → 默认档位）和指标
- `src/config.rs`：TOML 配置
- `deploy/`：`install.sh`（`<ip>` 走自签证书，`<域名> <邮箱>` 走 Let's Encrypt）、`relay-ip.toml`（IP 模式模板，本 fork 新增）、`relay.toml`（域名模式模板）、systemd 服务
- `examples/peer.rs`：客户端示例，含信任自签证书的写法

## 约定

- 文档（README、docs/）用中文，代码注释沿用上游的英文风格
- 与上游的差异尽量少、集中，方便 `git merge upstream/main`：改名 `baocode-relay` → `my-relay`，新增 IP 模式
- iroh 版本钉死（`=1.4.1`），升级时客户端要同步升级
- 验证：`cargo test`；NAT 测试 `tests/nat/run.sh` 只能在 Linux 上以 root 运行
