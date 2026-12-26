# 多多学 Duoduo Learn

> 个人自用主动回忆与 AI 结构化出题 App — 本地优先解析材料、按章省量出题、间隔复习防遗忘、腾讯云独立网关 + 电脑双周质检闭环。

## 核心能力（v2.0）

### 个人高效复习（去商业化外壳）
- **三栏清爽结构**：`复习`（今日到期复习 + 最近材料 + 错题入口）· `材料库`（材料 → 章节 → 题目三层浏览 + 随机 5 题）· `错题本`，设置入口置于右上角
- **真正间隔复习**：答错不再扣心停学，改为本轮末尾重练并缩短复习间隔；隔日独立答对才拉长间隔（1 → 3 → 7 → 14 → 30 天）
- **沉浸答题与原文依据**：支持单选、判断、填空、配对、排序、问答六类题型；作答后展示原文依据短引文；填空题优先本地等价快判；问答题支持三态自评与可选 AI 点评；右上角随时标错、人工改判或移出复习（可撤销）
- **单向接收「知行」分享**：接收微信读书划线、B 站视频链接及多张图片，进入统一可见的「待出题材料清单」

### 结构化解析与降 Token
- 按文件 SHA-256 指纹本地缓存结构化材料与分块，同一本书不再整本重复上传
- **PDF**：本地解析目录与文字层、去页眉脚并按章切块；自动检出扫描/乱码/公式页，仅将用户勾选的少量难页（≤10 页）送云端识别后回写缓存
- **DOCX / 网页 / B 站字幕 / 图片**：本地解析 DOCX 标题与表格、网页按正文分节、B 站字幕保留时间码按话题切段、图片压缩至长边 ≤1600px JPEG
- 每次按章勾选 1–4 个块出题，强制每题返回来源块号与原文短引文并在本地核验

### 腾讯云独立网关与电脑双周质检
- `server/`：纯 Python 标准库独立网关，服务端托管 Google AI Studio 密钥并调用 `gemini-helium`（默认中等思考强度 `MEDIUM`），内置设备口令鉴权、预算限额、请求幂等、脱敏遥测库与独立 systemd/Caddy 部署脚本（见 [server/deploy/README.md](server/deploy/README.md)）
- `review_tool/`：纯 Python 电脑端离线双周审查与规则盲测工具（`biweekly_review.py` + `ab_eval.py`），自动全量列出投诉/改判/异常批次并分层抽样 20 道未投诉题，人工验收新规则后再手动发布，彻底停用自动静默改规则

## 本地测试

```bash
flutter pub get
flutter analyze
flutter test
pytest server/tests review_tool/tests -v
```

## 下载

前往 [Releases](https://github.com/305037991x-pixel/duoduo/releases) 页面下载最新签名的 Release APK。

## B站字幕接入文档

见 [docs/bilibili-login-auth-and-subtitle.md](docs/bilibili-login-auth-and-subtitle.md)。
