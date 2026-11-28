# my-relay

自己的 iroh 中继，部署在 VPS 上，让自己的多端项目（Rust、Flutter）互相连通。

fork 自 [baocode-dev/relay](https://github.com/baocode-dev/relay)（MIT），即 BaoCode 桌面端与手机之间用的中继。上游的英文说明见那个仓库；同步上游的方法见文末。

## 一、原理

各端用 [iroh](https://github.com/n0-computer/iroh)（QUIC，Rust）通信，每台设备的身份是一把 Ed25519 密钥，公钥就是它的 EndpointId，拨号只需要对方的 id：

1. 两端都连上这个中继（WebSocket over TLS，TCP 443）。
2. 先经中继建立连接，同时通过 UDP 7842 上的 QUIC 地址发现得知自己的公网地址，交换后尝试 UDP 打洞。
3. 打通就切到直连，中继退出；打不通（对称 NAT、只放行 TCP 的网络）就一直经中继。

两端之间是 iroh 自带的 TLS 1.3 端到端加密，中继只能看到加密后的包和两端的 id。

本仓库是 [`iroh-relay`](https://crates.io/crates/iroh-relay) 包成一个程序，外加：按设备公钥准入（封禁名单、白名单）、限速、指标、自签证书生成（`my-relay cert`）。

## 二、本机试一下

不用配置、不用 TLS：

```sh
cargo run -- --dev                                          # 明文 HTTP，127.0.0.1:3340
cargo run --example peer -- listen http://127.0.0.1:3340    # 打印自己的 id，回显收到的数据
cargo run --example peer -- dial http://127.0.0.1:3340 <上一步打印的 id>
```

## 三、部署到 VPS（只有 IP）

需要：Linux（systemd），放行 TCP 80、TCP 443、UDP 7842（云厂商的安全组也要放行）。

1. 拿到 Linux 二进制，二选一：
   - 推到 GitHub 后打 `v*` 标签，CI 会构建 x86_64 和 aarch64 的包，放到 Release 里。
   - 在 VPS 上直接编译：装好 Rust 后 `cargo build --release --locked --bin my-relay`。iroh 编译比较吃内存，1 GB 内存的机器可能要先加 swap。
2. 安装（第一个参数是 VPS 的公网 IP）：

   ```sh
   sudo BINARY=target/release/my-relay ./deploy/install.sh 203.0.113.7
   ```

   脚本会写 `/etc/my-relay/relay.toml`（模板是 `deploy/relay-ip.toml`），生成自签证书 `/etc/my-relay/cert.pem`，再装上 systemd 服务。
3. 把 VPS 上的 `/etc/my-relay/cert.pem` 拷到本地，随各客户端一起分发，用来信任中继。
4. 在任意地方检查：`curl -fsS --cacert cert.pem https://203.0.113.7/healthz`

以后有了域名：`sudo ./deploy/install.sh relay.example.com you@example.com`，改用 Let's Encrypt，客户端就不用再带证书了。运维细节（日志、封禁、限速、指标、Docker、反向代理）见 [docs/operations.md](docs/operations.md)。

## 四、只给自己的设备用

默认 `default_tier = "standard"`，任何知道地址的设备都能用（有限速）。只放行自己的设备：

1. 把各端的 EndpointId（64 位十六进制）写进 `/etc/my-relay/entitlements.json`，格式见 `deploy/entitlements.example.json`。
2. `relay.toml` 里设 `default_tier = ""`，打开 `entitlements = "/etc/my-relay/entitlements.json"`，再 `systemctl restart my-relay`。

之后增删设备只改 `entitlements.json`，几秒内生效，不用重启。

## 五、客户端怎么连

**Rust**：依赖 `iroh` 和 `iroh-relay`，版本和本仓库的 `Cargo.toml` 一致。完整例子见 [examples/peer.rs](examples/peer.rs)。

```rust
use iroh::{Endpoint, RelayMode, RelayUrl, endpoint::presets};
use iroh_relay::tls::CaTlsConfig;
use rustls::pki_types::{CertificateDer, pem::PemObject};

let relay: RelayUrl = "https://203.0.113.7".parse()?;
let roots = CertificateDer::pem_slice_iter(include_bytes!("cert.pem"))
    .collect::<Result<Vec<_>, _>>()?;
let endpoint = Endpoint::builder(presets::Minimal)          // 不用 n0 的公共发现服务
    .alpns(vec![b"my-app/1".to_vec()])
    .relay_mode(RelayMode::Custom([relay].into_iter().collect()))
    .ca_tls_config(CaTlsConfig::custom_roots(roots))         // 信任自签证书
    .bind()
    .await?;
```

另一端拨号时用 `EndpointAddr::from_parts(对方 id, [TransportAddr::Relay(relay)])`。对方的 id 要事先知道，比如扫码配对时交换，BaoCode 的做法见它仓库里的 `docs/mobile-link.md`。

**Flutter**：iroh 没有官方的 Dart 绑定，需要用 Rust 包一层，再通过 FFI 调用：

- 自己写：用 `flutter_rust_bridge`，Rust 部分照上面的写法。
- 参考 BaoCode 的 `packages/bao_iroh`（手写的 C 接口 + `dart:ffi`）。注意那个仓库是 **GPL-3.0**，直接拷代码的话你的 App 也要按 GPL 开源；而且它还没有自定义根证书的参数，要自己加上 `ca_tls_config`。

## 六、测试

```sh
cargo test                       # 单元测试 + 集成测试（真 iroh 端点经本机中继）
sudo tests/nat/run.sh            # 仅 Linux、要 root：锥形 / 对称 / 无 UDP 三种 NAT
cargo run --release --example soak -- <relay-url> [pairs] [minutes]
```

## 七、同步上游

```sh
git fetch upstream
git merge upstream/main          # 冲突主要会在改名的地方
```

## 许可

MIT，见 [LICENSE](LICENSE)。保留了上游的版权声明。
