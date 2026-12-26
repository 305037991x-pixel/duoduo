# 多多学独立网关

服务只监听 `127.0.0.1:18762`。在腾讯云安装 Python 3.11 或以上版本，确保 `/usr/bin/python3` 符合要求。网关和本地审查只用标准库。以下安装命令从仓库根目录执行。

## 安装和验证

先由管理员在服务器创建 `/etc/duoduo-gateway/gateway.env`，仅 root 可读。将占位值替换为已有凭据。手机只配置设备口令，审查电脑使用不同的只读口令。不要把环境文件放入仓库。

```dotenv
GEMINI_API_KEY=<服务端密钥>
DEVICE_TOKENS=<设备口令一>,<设备口令二>
REVIEW_READ_TOKEN=<只读口令>
GEMINI_MODEL=gemini-helium
GEMINI_THINKING_LEVEL=MEDIUM
DAILY_TOKEN_BUDGET=500000
# GEMINI_PROXY=http://127.0.0.1:7890
```

执行 `sudo bash server/deploy/deploy.sh`。脚本只安装并重启 duoduo-gateway，数据存入 `/var/lib/duoduo-gateway/telemetry.sqlite3`。本机直接运行 `python -m server.gateway` 时默认使用当前目录的 `duoduo_telemetry.sqlite3`，可用 `TELEMETRY_DB` 指定路径。

将以下一行放进目标 HTTPS 站点的 Caddy 配置，和其它路径的 handle 规则同级。站点若有兜底反代，应放在无路径的 handle 块中。脚本不会自行修改共享站点。

```caddy
import /etc/duoduo-gateway/Caddyfile.duoduo
```

```sh
sudo caddy validate --config /etc/caddy/Caddyfile && sudo systemctl reload caddy
curl --fail -H "Authorization: Bearer $DEVICE_TOKEN" https://example.org/duoduo-api/api/v1/health
```

将示例域名替换为实际站点。检查返回的模型、规则版本和当日用量。撤销设备时，从环境文件移除对应口令后执行 `sudo systemctl restart duoduo-gateway`。未配置只读口令时，设备口令也能导出。

## 费用和数据

- 按北京时间自然日统计模型返回的总 Token。达到预算后拒绝下一次调用，最后一次调用可能跨过上限。手机重发同一出题请求应保持请求编号和内容一致。结果在单进程内保留 10 分钟，重启会清空。
- 纯图片无文本块时先用 LOW 识别再出题，最多 10 张，返回合计用量。有文本块时引用必须来自这些块。难页接口每次最多 10 项，客户端须将 PDF 拆成单页再上传。
- 事件按 event_id 去重。题目快照使用 question_id、source_type、question_type 和 rules_version。payload 可传 content、options、answer、explanation、evidence_quote、source_chunk_id、page、chapter、reason、note 等短字段，每段至多 300 字。作答和改判事件仅用 reference_answer 存标准答案。不要上传个人作答、整书或凭据。
- deck_adopted 用 adopted_count 表示采纳题数。answer_submitted 用 correct 记录作答正误。人工抽检标注用 bad_question，归因用 attribution 的 parse、generation 或 judge。删除样本时提交 question_ids 或 material_hashes 数组，两者取并集。
- 抽检事件和批次保留 30 天，仅含用量和调用状态的记录保留 90 天。异常和引文缺失按服务端校验统计。预览采纳率为期内采纳题数除以通过校验题数，改判率为改判事件数除以提交事件数。跨期采纳或改判会影响比率。缓存命中率按缓存输入 Token 占总输入 Token 计算。

## 双周审查

保留仓库中 server 和 review_tool 两个目录。电脑端可将只读口令放入环境变量 REVIEW_READ_TOKEN，或显式传入 `--token`。审查工具只读取网关导出接口或本地文件。

```sh
python review_tool/biweekly_review.py --gateway-url https://example.org/duoduo-api --days 14 --seed 42 --out-dir review
python review_tool/biweekly_review.py --input-json export.json --days 14 --seed 42 --out-dir review
```

本地输入也接受 `--input-sqlite copy.sqlite3` 和 `--input-jsonl events.jsonl`。SQLite 使用完整的数据库副本。JSONL 每行一个事件，混合导出时每行添加 table 字段，取 model_calls、generation_runs 或 review_events。只有事件时无法还原用量和批次。

打开 review/biweekly_report.html，先查全量投诉、改判、异常批次，再核查按来源和题型分层抽取的 20 道未投诉题。summary.csv 提供合计和版本对比，events.jsonl 保留脱敏事件。可在本地副本补充人工标注后用同一种子重新生成报告。

## 固定样本盲测和回退

当前规则和候选规则各用一个 UTF-8 JSON 文件，文件名为版本号加 .json。内置 v1 的内容如下。

```json
{"version":"v1","instructions":"覆盖材料中的不同知识点，难度适中，干扰项应合理且无歧义。"}
```

候选文件例如 `v2.json`。修改内容时必须更换版本号。固定样本 samples.jsonl 每行一个出题请求，不需要 request_id。

```json
{"material_hash":"abcdef0123456789","source_type":"text","parser_version":"v1","question_count":1,"chunks":[{"id":"c1","text":"地球的天然卫星是月球。"}]}
```

```sh
python review_tool/ab_eval.py --samples samples.jsonl --current v1.json --candidate v2.json --seed 42 --dry-run
```

离线比较可在每行增加 responses 对象，以两个版本号为键，值为对应的出题响应。没有录制结果时仅检查结构，未实测的数值为 null。

实测前将同一份 v2.json 安装到服务器，保留旧版本。规则目录和版本文件须允许服务读取，仅管理员可写。

```sh
sudo install -m 0644 v2.json /etc/duoduo-gateway/rules/v2.json
sudo systemctl restart duoduo-gateway
```

电脑端设好 DEVICE_TOKEN，将上述 `--dry-run` 替换为 `--gateway-url https://example.org/duoduo-api`。每份样本每版本各调用一次，共用当日预算，计入批次和用量。网关只接受已安装的版本号。通过率按通过题数除以请求题数计算，重复率和依据覆盖率按模型实际输出题数计算。B_minus_A 表示 B 组减去 A 组。记录判断后用同样的种子和文件执行 `--dry-run --reveal` 查看分组，无需再次付费。

人工确认收益后在服务器执行 `sudo bash server/deploy/deploy.sh --activate v2`，回退执行 `sudo bash server/deploy/deploy.sh --activate v1`。每次切换后重新检查 health。盲测本身不会更改线上版本。
