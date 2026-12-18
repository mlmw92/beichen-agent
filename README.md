# 北辰 Agent

北辰运维平台运行在被监控节点上的 Go 采集代理（模块 `github.com/mlmw92/yingzhao`，入口 `cmd/agent`）。

负责主机与中间件指标采集、集中日志采集上报、节点操作执行、入侵防御联动、网闸代理与自升级。默认以 `collect` 模式运行；也支持 `edge` / `hub` 两种网闸代理模式。

## 实现的功能

### 采集与上报

- **主机指标**：CPU、内存、磁盘、网络、负载、进程、用户、监听端口、防火墙状态与规则、主机信息（OS / 内核 / CPU / 内存 / 磁盘）。
- **中间件实例**：MySQL（含主从）、PostgreSQL、Redis、Nginx（含 access log 解析）、Kafka、RocketMQ、RabbitMQ、MongoDB、Elasticsearch、ClickHouse、Nacos、ZooKeeper、FastDFS、Docker 容器与 daemon、Kubernetes 集群 / Pod / 工作负载 / Service 清单。
- **安全采集**：SSH 登录与暴力破解检测、文件完整性监测（FIM）、基线检查、异常进程、sudo 审计、空口令账户检查。
- **集中日志**：按 `logSources` 配置读取本机日志文件，默认只上传命中 `patterns` 的行；支持多行合并、读取偏移持久化、按来源/模式计数；Pod 日志可按 kubelet 路径解析出 Pod 身份。
- **上报与缓冲**：指标批量上报、指数退避重试；Server 不可达时把时序点写入本地磁盘 spool（默认 8 MiB，可配置上限或关闭），恢复后随下一次上报补传。

### 运维与安全

- **节点操作（ops）**：接收服务端下发的白名单动作（诊断包、查询服务状态、重启指定 systemd 单元、文件分发等），执行回执随下一次上报返回；本机 `guards.ops` 护栏决定允许执行的动作，写操作需同时开启 `write: true` 并配置白名单 `units` / 目录 `dirs`。
- **入侵防御**：受控 fail2ban 联动，仅管理专属 jail 配置与封禁事件采集，不修改用户既有 jail 配置。
- **中间件凭据加密**：支持 `enc:` 前缀的国密 SM4 密文配置（CBC + SM3 HMAC 完整性校验），由 `cryptoKey` 解密。

### 网闸代理与自升级

- **代理模式**：`edge` 在本地监听汇聚采集 Agent 上报，通过 mTLS 隧道转发到 `hub`；断连期间环形缓冲，重连补发。`hub` 还原 HTTP 请求转发到真实 Server。
- **自升级**：响应服务端 `upgrade` 指令，从 `/bin/linux/<arch>/agent` 下载新二进制，校验 SHA256（启用 Agent 认证时同时校验 HMAC），原子替换并重启；启动时上报自身二进制 SHA256 作为升级完成判定依据。

## 目录结构

```text
cmd/agent/                 进程入口：参数解析、配置加载、采集/上报主循环、代理模式分发
internal/version/          版本信息（Version / BuildTime / GoVersion，编译期 ldflags 注入）
internal/model/            上报与配置共用的数据模型（指标、日志、操作、安全、风险）
internal/agent/
  config/                  agent.yaml 结构、默认值、校验（日志、spool、护栏、代理等）
  collector/               主机/中间件/容器/K8s/安全/端口/防火墙/日志采集器
  reporter/                指标上报与磁盘 spool 缓冲
  logship/                 日志批量上行（独立于指标上报接口）
  ops/                     下行操作执行器与本机护栏（guards）
  defense/                 受 fail2ban 入侵防御
  crypto/                  中间件密码 SM4 加解密
  proxy/                   edge / hub 网闸代理（TLS 隧道、连接池、缓冲、重连）
  upgrader/                自升级脚本生成与升级信号处理
```

## 配置说明

默认读取当前目录下的 `agent.yaml`，可用 `-config` 指定路径：

```bash
./bin/agent -config /etc/monitor-agent/agent.yaml
./bin/agent -version
```

### 顶层字段

| 字段 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `mode` | string | `collect` | 运行模式：`collect`（采集）\| `edge`（网闸区 A 边界代理）\| `hub`（网闸区 B 边界代理） |
| `serverURL` | string | `http://127.0.0.1:8080` | Server 接收地址；Edge 模式填 Hub 地址，Hub 模式填真实 Server 地址 |
| `node` | string | 本机 hostname | 节点名 |
| `group` | string | `default` | 分组 |
| `secret` | string | 空 | Agent 接入授权密钥（与 Server `agentAuth.secret` 一致时启用鉴权） |
| `labels` | map[string]string | 空 | 自定义标签（`key: value`），用于业务范围与资产标签 |
| `interval` | int | `15` | 采集间隔（秒） |
| `batchSize` | int | `200` | 单批最大指标数 |
| `collectTimeout` | int | `8` | 单个采集任务超时（秒）；`0` 表示不限制 |
| `cryptoKey` | string | 空（内置默认密钥） | 中间件密码 SM4 解密主密钥；密文以 `enc:` 前缀标识 |
| `collectors` | object | 见下 | 采集项开关 |
| `portChecks` | []string | 空 | TCP 端口存活检测列表，如 `["80","443","3306"]`，需开启 `collectors.port` |
| `security` | object | 见下 | 安全采集配置，需开启 `collectors.security` |
| `proxy` | object | 见下 | 网闸代理配置，`mode=edge/hub` 时生效 |
| `guards` | object | 见下 | 本机下行操作与文件分发护栏 |
| `logSources` | []object | 空（不采集日志） | 集中日志采集来源 |
| `logOffsetsFile` | string | `/var/lib/monitor-agent/log_offsets.json` | 日志读取偏移落盘路径（重启不丢进度） |
| `spoolFile` | string | `/var/lib/monitor-agent/report_spool.jsonl` | 上报磁盘缓冲文件路径 |
| `spoolMaxMB` | int | `8` | 磁盘缓冲上限（MB）；显式 `0` 关闭缓冲 |
| `spoolServerBodyLimitMB` | int | `16` | Agent 认为的 Server 单次上报体上限（MB），用于计算补传预算 |
| `redisInstances` | []object | 空 | Redis 实例连接配置 |
| `mysqlInstances` | []object | 空 | MySQL 实例连接配置 |
| `postgresInstances` | []object | 空 | PostgreSQL 实例连接配置 |
| `mongoInstances` | []object | 空 | MongoDB 实例连接配置 |
| `fastdfsInstances` | []object | 空 | FastDFS 实例连接配置 |
| `nginxInstances` | []object | 空 | Nginx 实例连接配置 |
| `kafkaInstances` | []object | 空 | Kafka 实例连接配置 |
| `dockerInstances` | []object | 空 | Docker daemon 连接配置 |
| `rocketmqInstances` | []object | 空 | RocketMQ 实例连接配置 |
| `k8sInstances` | []object | 空 | Kubernetes 集群连接配置 |
| `rabbitmqInstances` | []object | 空 | RabbitMQ 实例连接配置 |
| `elasticsearchInstances` | []object | 空 | Elasticsearch 实例连接配置 |
| `clickhouseInstances` | []object | 空 | ClickHouse 实例连接配置 |
| `nacosInstances` | []object | 空 | Nacos 实例连接配置 |
| `zookeeperInstances` | []object | 空 | ZooKeeper 实例连接配置 |

### `collectors` 采集项开关

默认开启：`cpu`、`memory`、`disk`、`network`、`process`、`load`、`security`。

默认关闭（按需设为 `true`）：`redis`、`mysql`、`postgres`、`nginx`、`nginxLog`、`kafka`、`docker`、`rocketmq`、`k8s`、`mongodb`、`fastdfs`、`rabbitmq`、`elasticsearch`、`clickhouse`、`nacos`、`zookeeper`、`port`。

> YAML 中未写出的字段保留默认值；关闭安全采集需显式写 `security: false`。

### 中间件/容器实例配置

| 配置键 | 字段 |
|--------|------|
| `redisInstances` | `name`、`addr`、`password`、`db`、`topology`（`standalone` / `replication` / `sentinel` / `cluster`）、`sentinelName`、`exporterURL` |
| `mysqlInstances` | `name`、`addr`、`user`、`password`、`topology`（`standalone` / `replication` / `cluster`）、`exporterURL` |
| `postgresInstances` | `name`、`addr`、`database`、`user`、`password`、`sslMode`（`disable` / `require` / `verify-ca` / `verify-full`）、`topology`（`standalone` / `replication`）、`exporterURL` |
| `mongoInstances` | `name`、`addr`、`user`、`password`、`authSource`、`database`、`topology`（`standalone` / `replicaset` / `sharded`）、`exporterURL` |
| `fastdfsInstances` | `name`、`role`（`tracker` / `storage`）、`addr`、`group`、`exporterURL` |
| `nginxInstances` | `name`、`addr`、`statusPath`、`exporterURL`、`insecureTLS`、`accessLog`、`logFormat`（`combined` / `combined_timed`） |
| `kafkaInstances` | `name`、`addr`、`version`、`exporterURL` |
| `dockerInstances` | `name`、`addr`（如 `unix:///var/run/docker.sock` 或 `tcp://10.0.0.1:2375`） |
| `rocketmqInstances` | `name`、`addr`、`exporterURL` |
| `k8sInstances` | `name`、`apiServer`、`kubeconfig`、`token`、`insecureTLS`、`metricsServer`、`exporterURL`、`includeSystemNamespaces` |
| `rabbitmqInstances` | `name`、`addr`、`username`、`password` |
| `elasticsearchInstances` | `name`、`addr`、`username`、`password` |
| `clickhouseInstances` | `name`、`addr`、`username`、`password` |
| `nacosInstances` | `name`、`addr`、`contextPath` |
| `zookeeperInstances` | `name`、`addr` |

> 实例的 `password` / `token` / `kubeconfig` 仅保存在 Agent 本地，不上报 Server。`exporterURL` 留空时走直连采集。

### `logSources` 集中日志来源

| 字段 | 默认值 | 说明 |
|------|--------|------|
| `id` | 必填 | 来源唯一标识（小写字母开头，只含小写字母/数字/下划线；同时是存储分片名与指标前缀） |
| `paths` | 必填 | 日志文件绝对路径列表，不得含 `..` |
| `patterns` | 空 | 关心的行：`name`（指标名后缀，不能重复/含空格/连字符）+ `regex`（正则） |
| `all` | `false` | 为 `true` 时忽略 `patterns`，上传全部行（需显式开启） |
| `podLogs` | `false` | 声明路径是 kubelet 容器日志（必须位于 `/var/log/pods/` 下），上报时解析 Pod 身份 |
| `multiline.startPattern` | 空 | 新日志行首正则；不匹配的行视为上一条的续行 |
| `multiline.maxLines` | `50`（最大 `500`） | 单条日志最多合并行数 |
| `maxLinesPerRound` | `2000`（最大 `20000`） | 单轮单文件最大读取行数 |
| `maxBytesPerRound` | `4194304`（4 MiB，最大 32 MiB） | 单轮单文件最大读取字节数 |

> 未配置 `patterns` 时必须显式 `all: true`，否则启动校验失败；日志配置错误会在启动期直接报错。

### `security` 安全采集配置

| 字段 | 默认值 | 说明 |
|------|--------|------|
| `fimPaths` | `/etc/passwd`、`/etc/shadow`、`/etc/group`、`/etc/ssh/sshd_config`、`/etc/sudoers` | 文件完整性监测（SHA256 基线比对）路径列表 |
| `fimBaselinePath` | 空（使用默认路径） | 本地 FIM 基线持久化路径 |
| `sshLogPaths` | 空（自动探测 `/var/log/auth.log` 与 `/var/log/secure`） | SSH 登录日志路径 |
| `bruteForceThreshold` | `5` | 同一来源 IP 在时间窗口内失败登录超过此次数判定为暴力破解 |
| `bruteForceWindowSec` | `300` | 暴力破解检测时间窗口（秒） |
| `weakPasswordCheck` | `true` | 检查 `/etc/shadow` 空口令账户（需要 root 权限） |

### `proxy` 网闸代理配置（`mode=edge/hub`）

| 字段 | 适用模式 | 默认值 | 说明 |
|------|----------|--------|------|
| `listen` | edge / hub | Edge `:18080`，Hub `:8443` | 监听地址（Edge 本地汇聚口；Hub TLS 监听口） |
| `hubAddr` | edge | 空 | Hub 地址 `host:port`（如 `10.0.0.2:8443`），Edge 主动拨出 TLS 隧道 |
| `serverURL` | hub | 空 | 真实 Server 地址，Hub 将还原的请求转发至此 |
| `tlsCert` | edge / hub | 空 | TLS 证书文件路径 |
| `tlsKey` | edge / hub | 空 | TLS 私钥文件路径 |
| `tlsCa` | edge / hub | 空 | CA 证书文件路径（mTLS 双向校验） |
| `bufferSize` | edge | `1000` | 断连期间内存缓冲条数，满时丢弃最旧请求并计数 |
| `poolSize` | edge | `2` | 到 Hub 的并发隧道连接数 |

### `guards.ops` 本机护栏

| 字段 | 默认值 | 说明 |
|------|--------|------|
| `readOnly` | `true` | 是否允许只读动作（节点诊断包 / 查询服务状态） |
| `write` | `false` | 是否允许写动作（重启服务）；必须同时配置 `units` 才生效 |
| `units` | 空 | 允许写操作的 systemd 单元清单（可省略 `.service` 后缀） |
| `file.write` | `false` | 是否允许文件分发（`file.push`）；必须同时配置 `file.dirs` 才生效 |
| `file.dirs` | 空 | 允许写入的绝对目录前缀清单，如 `["/opt/app/conf"]` |

### 各类监控配置示例

以下示例按监控类型拆分，实际使用时合并到同一份 `agent.yaml`；`collectors` 只需保留一份并打开对应开关。修改配置后需重启 Agent 生效。

#### 主机监控、端口检测与安全采集

```yaml
serverURL: "http://127.0.0.1:8080"
node: "web-01"
group: "default"
secret: ""
interval: 15
batchSize: 200
collectTimeout: 8

collectors:
  cpu: true
  memory: true
  disk: true
  network: true
  process: true
  load: true
  port: true                 # 端口存活检测，需配合 portChecks
  security: true             # 安全采集（默认 true）

portChecks: ["80", "443", "3306", "6379"]

security:                    # 可选；全部字段均有默认值，可整段省略
  fimPaths:
    - /etc/passwd
    - /etc/shadow
    - /etc/group
    - /etc/ssh/sshd_config
    - /etc/sudoers
  fimBaselinePath: ""        # 留空使用默认路径
  sshLogPaths: ["/var/log/auth.log"]
  bruteForceThreshold: 5
  bruteForceWindowSec: 300
  weakPasswordCheck: true
```

#### Redis

```yaml
collectors:
  redis: true

redisInstances:
  # 单机
  - name: "redis-standalone"
    addr: "127.0.0.1:6379"
    password: "yourpassword"       # 仅存本地，不上报
    topology: "standalone"

  # 哨兵：addr 填任一哨兵节点，sentinelName 填 master 名称
  - name: "redis-sentinel"
    addr: "127.0.0.1:26379"
    password: "yourpassword"
    topology: "sentinel"
    sentinelName: "mymaster"

  # 集群：addr 填任一集群节点，Agent 自动遍历全部 master
  - name: "redis-cluster"
    addr: "127.0.0.1:7000"
    password: "yourpassword"
    topology: "cluster"

  # exporter 模式：填写 exporterURL 后走 /metrics 拉取，不再直连
  - name: "redis-exporter"
    addr: "127.0.0.1:6379"
    password: ""
    topology: "standalone"
    exporterURL: "http://127.0.0.1:9121/metrics"
```

#### MySQL

```yaml
collectors:
  mysql: true

mysqlInstances:
  - name: "mysql-master"
    addr: "127.0.0.1:3306"
    user: "monitor"
    password: "yourpassword"       # 仅存本地，不上报
    topology: "standalone"         # standalone | replication | cluster

  # Group Replication / InnoDB Cluster：同集群节点 name 相同即归为一组
  - name: "mysql-cluster"
    addr: "127.0.0.1:3307"
    user: "monitor"
    password: "yourpassword"
    topology: "cluster"

  # exporter 模式（mysqld_exporter）
  - name: "mysql-exporter"
    addr: "127.0.0.1:3306"
    user: "monitor"
    password: ""
    topology: "standalone"
    exporterURL: "http://127.0.0.1:9104/metrics"
```

#### PostgreSQL

```yaml
collectors:
  postgres: true

postgresInstances:
  - name: "pg-primary"
    addr: "127.0.0.1:5432"
    database: "postgres"
    user: "monitor"
    password: "yourpassword"       # 仅存本地，不上报
    sslMode: "disable"             # disable | require | verify-ca | verify-full
    topology: "standalone"         # standalone | replication

  # exporter 模式（postgres_exporter）
  - name: "pg-exporter"
    addr: "127.0.0.1:5432"
    database: "postgres"
    user: "monitor"
    password: ""
    sslMode: "disable"
    topology: "standalone"
    exporterURL: "http://127.0.0.1:9187/metrics"
```

#### MongoDB

```yaml
collectors:
  mongodb: true

mongoInstances:
  # 副本集多成员请使用相同 name 归为同一副本集
  - name: "prod-mongo"
    addr: "10.0.0.10:27017"
    user: "monitor"
    password: "yourpassword"       # 仅存本地，不上报
    authSource: "admin"
    database: "appdb"              # 留空则不采集库存储/对象统计
    topology: "replicaset"         # standalone | replicaset | sharded
    # exporterURL: "http://127.0.0.1:9216/metrics"  # 可选，填写后走 mongodb_exporter
```

#### Nginx

```yaml
collectors:
  nginx: true
  nginxLog: true                   # 访问日志解析开关，大屏 Nginx 分析依赖它

nginxInstances:
  - name: "nginx-01"
    addr: "127.0.0.1:80"
    statusPath: "/nginx_status"    # stub_status 路径
    accessLog: "/var/log/nginx/access.log"
    logFormat: "combined_timed"    # combined（默认）| combined_timed（含 $request_time）

  # VTS exporter 模式
  - name: "nginx-vts"
    addr: "127.0.0.1:80"
    statusPath: "/nginx_status"
    exporterURL: "http://127.0.0.1:9913/metrics"
```

> `accessLog` 仅在 `collectors.nginxLog: true` 时生效；`logFormat` 需与实际 Nginx `log_format` 一致，否则该行会被跳过。

#### Kafka

```yaml
collectors:
  kafka: true

kafkaInstances:
  - name: "kafka-cluster"
    addr: "127.0.0.1:9092"         # 任一 Broker 地址
    version: "2.8.0"               # 展示用版本号
    # exporterURL: "http://127.0.0.1:9308/metrics"  # 可选，kafka-exporter
```

#### Docker

```yaml
collectors:
  docker: true

dockerInstances:
  - name: "local-docker"
    addr: "unix:///var/run/docker.sock"
  # 远程 Docker：需开启 TCP 监听
  - name: "remote-docker"
    addr: "tcp://10.0.0.1:2375"
```

#### RocketMQ

```yaml
collectors:
  rocketmq: true

rocketmqInstances:
  - name: "rocketmq-cluster"
    addr: "127.0.0.1:9876"                       # NameServer 地址（用于标识）
    exporterURL: "http://127.0.0.1:5557/metrics" # 推荐/5.x 必填：RocketMQ exporter
```

> RocketMQ 5.x 请务必配置 `exporterURL` 走 exporter 模式；仅填 `addr` 直连在标准 5.x 上会因无 HTTP 管理 API 而失败。

#### Kubernetes

```yaml
collectors:
  k8s: true

k8sInstances:
  # 方式①：kubeconfig 文件认证
  - name: "prod-cluster"
    kubeconfig: "/root/.kube/config"   # 仅存本地，不上报
    insecureTLS: true                  # 自签名证书可跳过校验
    metricsServer: true                # 启用 metrics-server 采集节点 CPU/内存
    includeSystemNamespaces: false     # 台账清单是否包含系统命名空间，默认 false

  # 方式②：apiServer + ServiceAccount Token
  - name: "staging-cluster"
    apiServer: "https://10.0.0.2:6443"
    token: "<service-account-token>"   # 仅存本地，不上报
    insecureTLS: true
    metricsServer: false
    # exporterURL: "http://127.0.0.1:8080/metrics"  # 可选，kube-state-metrics

  # k3s 示例
  - name: "k3s-cluster"
    kubeconfig: "/etc/rancher/k3s/k3s.yaml"
    insecureTLS: true
    metricsServer: true
```

#### FastDFS

```yaml
collectors:
  fastdfs: true

fastdfsInstances:
  - name: "tracker-1"
    role: "tracker"                 # tracker | storage
    addr: "10.0.0.20:22122"
    group: ""                       # tracker 留空
  - name: "storage-1"
    role: "storage"
    addr: "10.0.0.21:23000"
    group: "group1"
    exporterURL: "http://127.0.0.1:9300/metrics"  # 完整指标依赖 fastdfs_exporter
```

> FastDFS 无标准直连接口：仅配置 `addr` 时只做 TCP 存活探测；空间、IO、Storage 状态等完整指标需配置 `exporterURL`。`exporterURL` 返回的是整个 group 的总量，建议只挂在一个 storage 实例上，避免重复累加。

#### RabbitMQ

```yaml
collectors:
  rabbitmq: true

rabbitmqInstances:
  # 采集走 rabbitmq_prometheus 插件（默认 15692），无需额外 exporter
  - name: "rabbitmq-01"
    addr: "127.0.0.1:15692"
    # username: ""                 # 仅在管理端口反代等需要 Basic Auth 时填写
    # password: ""
```

#### Elasticsearch

```yaml
collectors:
  elasticsearch: true

elasticsearchInstances:
  - name: "es-01"
    addr: "http://127.0.0.1:9200"
    username: ""                   # 开启安全认证时填写
    password: ""
```

#### ClickHouse

```yaml
collectors:
  clickhouse: true

clickhouseInstances:
  - name: "ch-01"
    addr: "127.0.0.1:8123"         # HTTP 端口
    username: "default"
    password: ""
```

#### Nacos

```yaml
collectors:
  nacos: true

nacosInstances:
  - name: "nacos-01"
    addr: "127.0.0.1:8848"
    contextPath: "/nacos"
```

#### ZooKeeper

```yaml
collectors:
  zookeeper: true

zookeeperInstances:
  - name: "zk-01"
    addr: "127.0.0.1:2181"
```

> ZooKeeper 走四字命令 `mntr`；若服务端配置了 `4lw.commands.whitelist`，需包含 `mntr`。

#### 集中日志

```yaml
logSources:
  - id: applog                    # 小写字母开头，仅含小写字母/数字/下划线
    paths: ["/var/log/myapp/app.log"]
    patterns:
      - { name: err, regex: "(?i)\\berror\\b" }
    multiline: { startPattern: "^\\d{4}-", maxLines: 20 }
    maxLinesPerRound: 2000
    maxBytesPerRound: 4194304

  # 容器日志：路径必须位于 /var/log/pods/ 下，Agent 会解析 Pod 身份
  - id: podlog
    podLogs: true
    paths: ["/var/log/pods/*/*/*.log"]
    all: true

logOffsetsFile: "/var/lib/monitor-agent/log_offsets.json"
```

#### 上报缓冲与下行操作护栏

```yaml
spoolFile: "/var/lib/monitor-agent/report_spool.jsonl"
spoolMaxMB: 8                     # 0 表示关闭磁盘缓冲
spoolServerBodyLimitMB: 16

guards:
  ops:
    readOnly: true                # 只读动作默认放行
    write: false                  # 写动作默认禁止；需同时配置 units
    units: ["nginx.service"]      # 允许重启的 systemd 单元
    file:
      write: false                # 文件分发默认禁止；需同时配置 dirs
      dirs: ["/opt/app/conf"]
```

#### 网闸代理模式（Edge / Hub）

**Edge（网闸区 A 边界代理）**

```yaml
mode: "edge"
node: "edge-proxy"
group: "proxy"
secret: "<KEY>"
interval: 15
serverURL: "https://10.0.0.2:8443"   # Hub 地址（用于 Edge 上报自监控指标）

proxy:
  listen: ":18080"
  hubAddr: "10.0.0.2:8443"
  tlsCert: "/etc/monitor-agent/certs/edge.crt"
  tlsKey: "/etc/monitor-agent/certs/edge.key"
  tlsCa: "/etc/monitor-agent/certs/ca.crt"
  bufferSize: 1000
  poolSize: 2
```

**Hub（网闸区 B 边界代理）**

```yaml
mode: "hub"
node: "hub-proxy"
group: "proxy"
secret: "<KEY>"
interval: 15
serverURL: "http://127.0.0.1:8080"   # 真实 Server

proxy:
  listen: ":8443"
  tlsCert: "/etc/monitor-agent/certs/hub.crt"
  tlsKey: "/etc/monitor-agent/certs/hub.key"
  tlsCa: "/etc/monitor-agent/certs/ca.crt"
  serverURL: "http://127.0.0.1:8080"
```

> 完整字段定义与校验逻辑以 `internal/agent/config/config.go` 及对应测试为准。

## 测试

```bash
# 全量单元测试
go test ./...

# 仅跑某个包
go test ./internal/agent/collector/...
go test ./internal/agent/config/...

# 带竞态检测（改动并发相关代码后建议执行）
go test -race ./...

# 查看覆盖率
go test -cover ./...
```

测试不依赖真实 Server 与中间件实例；涉及真实文件/进程的用例使用临时目录或可控桩。若环境未安装 Go，先准备 Go 1.26+ 工具链（版本要求见 `go.mod`）。

## 构建

### 本机构建

```bash
make build          # 输出 bin/agent（当前 OS/架构）
make test           # go test ./...
make clean
```

### 交叉编译 Linux 二进制

版本号统一来自仓库根目录 `VERSION`，构建时通过 ldflags 注入：

```bash
VERSION=$(cat VERSION)
BUILD_TIME=$(date -u +%Y-%m-%dT%H:%M:%SZ)
GOOS=linux GOARCH=amd64 go build \
  -ldflags "-X github.com/mlmw92/yingzhao/internal/version.Version=$VERSION -X github.com/mlmw92/yingzhao/internal/version.BuildTime=$BUILD_TIME" \
  -o bin/agent-linux-amd64 ./cmd/agent
```

`arm64`、`arm` 同理替换 `GOARCH` 与输出文件名（如 `bin/agent-linux-arm64`）。

## 升级与发版

Agent 与 Server 独立发版，Agent 版本号以本仓库 `VERSION` 为准。

### 1. 修改版本并构建

修改 `VERSION`（如 `1.45.2`），按上一节构建各架构 Linux 二进制。

### 2. 制作升级包

打成 tar.gz 升级包，根目录包含 `manifest.json` 与各架构二进制：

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

### 3. 发布到分发目录

在 Server 的「版本升级 → Agent 升级」上传并应用升级包（或手动发布）：

- 二进制放到 `<agentBinDir>/agent/linux/<arch>/agent`；
- 同步写入 `<agentBinDir>/agent/VERSION` 为本次版本（未填组件 `version` 时取升级包版本）。

手动替换二进制时也必须同步更新 `<agentBinDir>/agent/VERSION`，否则平台不会提示有更新。

### 4. 节点在线升级

- 主机列表将节点上报版本与 `agent/VERSION` 比较，显示更新红点；
- 点击单机「升级」或「批量升级」后，Server 下发 `upgrade` 指令；
- Agent 从 `/bin/linux/<arch>/agent` 下载新二进制，校验 SHA256（启用 Agent 认证时同时校验 HMAC 签名），备份旧二进制并原子替换，随后重启服务；升级脚本日志位于 `/var/log/monitor-agent-upgrade.log`；
- 升级成功后 Agent 上报的新二进制 SHA256 与目标一致，平台据此判定完成；失败时脚本会回滚旧二进制，Agent 保持原版本继续运行。
