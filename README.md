# 北辰 Agent

北辰运维平台的 Go Agent，负责主机/中间件指标采集、日志上报、Ops 指令执行、入侵防护与自升级。

## 构建与测试

```bash
go build ./...
go test ./...
```

版本号统一来自仓库根目录 `VERSION`，通过 ldflags 注入：

```bash
VERSION=$(cat VERSION)
BUILD_TIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)
GOOS=linux GOARCH=amd64 go build \
  -ldflags "-X github.com/mlmw92/yingzhao/internal/version.Version=$VERSION -X github.com/mlmw92/yingzhao/internal/version.BuildTime=$BUILD_TIME" \
  -o bin/agent-linux-amd64 ./cmd/agent
```

`arm64`、`arm` 同理替换 `GOARCH` 与输出文件名。

## 独立发版与更新流程

北辰 Server 与 Agent 已拆分发版，Server 版本号不再代表 Agent 最新版本。

1. 修改 `VERSION`（如 `1.45.2`），按上一节构建各架构二进制。
2. 打成 Server 系统升级页可上传的 tar.gz 升级包，根目录包含 `manifest.json` 与二进制：

```json
{
  "version": "1.45.2",
  "notes": "Agent 1.45.2",
  "components": [
    {"name": "agent", "arch": "amd64", "source": "agent-linux-amd64", "action": "replace", "mode": "0755", "version": "1.45.2"},
    {"name": "agent", "arch": "arm64", "source": "agent-linux-arm64", "action": "replace", "mode": "0755", "version": "1.45.2"}
  ]
}
```

3. 在 Server 的「版本升级 → Agent 升级」页签上传并应用该包（Server 升级页签当前为后期再做占位）：Server 把二进制放到 `<agentBinDir>/agent/linux/<arch>/agent`，并写入 `<agentBinDir>/agent/VERSION` 为组件版本（未填 `version` 时取升级包版本）；仅含 Agent 组件的包不会重启 Server。
4. 主机列表会以节点上报版本与 `agent/VERSION` 比较显示更新红点，点击单机「升级」或「批量升级」下发：Server 按 CDN 二进制 SHA256 下发 `upgrade` 指令，Agent 从 `/bin/linux/<arch>/agent` 下载并校验 SHA256（启用 Agent 认证时同时校验 HMAC 签名），原子替换自身并重启，上报的新摘要与目标一致即判定完成。
5. 手动发布（不走升级包）时，除替换二进制外也必须同步写入 `<agentBinDir>/agent/VERSION`，否则主机列表不会提示新版本。
