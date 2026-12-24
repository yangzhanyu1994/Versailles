# 中文云端服务配置与验证

## 面壁智能

在“服务商”中选择“面壁智能（ModelBest）”，核对地址 `https://api.modelbest.cn/v1`。输入密钥后自动请求模型列表，也可手填模型 ID。选择 MiniCPM5 可使用文字问答，选择 MiniCPM-V 可在原有屏幕上下文流程中使用图片。模型列表不代表账号有足够余额或对应调用额度。仅为文档列出的视觉型号开启图片输入，切换到未知型号后仅发送文字。

若自行部署了 MiniCPM，请选择“兼容 OpenAI 的服务”，填写自己的服务地址和模型 ID。该路径使用自部署服务的凭据。以上均为文本生成服务，不能代替决策服务。

协议见 [MiniCPM 文本模型说明](https://github.com/OpenBMB/MiniCPM/) 和 [视觉 API](https://github.com/OpenBMB/MiniCPM-o/blob/main/docs/api.md)。

## MiniCPM-o 5.5 全双工

在“设置 › 语音”中打开“MiniCPM-o 5.5 · 全双工实时对话”。选择全模态（语音和画面）或仅音频，填写官方地址 `wss://api.modelbest.cn/v1/realtime` 或自部署地址，以及 API 密钥。密钥保存在 macOS 钥匙串，不会写入配置文件。全模态可设置画面切片数（1–4）。连接测试只建立会话并等待 `session.created`，不发送麦克风或屏幕内容。

开启后，快捷键进入连续对话：模型负责听说，全模态下同时观看屏幕。需要操作 Mac 时，模型调用 `perform_desktop_request`，由 Versailles 本地动作引擎执行，确认和安全规则不变，结果通过 `input.tool_result` 回传。模型直接生成语音时，本地合成不会再朗读同一句。插话会立刻停止本地播放。

协议见 [MiniCPM-o 5.5 实时协议](https://platform.modelbest.cn/console/docs/api/o5_5)。真实会话、首包音频和打断仍需在 Mac 上实测。

## 豆包流式语音识别

1. 在“服务商”中添加“豆包 · 流式语音识别”。初始为停用状态。
2. 使用新版豆包语音控制台的 API Key。资源 ID 填在模型栏。默认是 2.0 小时版，请根据实际开通情况选择。这里的列表是客户端内置的资源选项，无法查询账号是否已开通。
3. 确认愿意将录音发送到豆包后，开启该项并保存。在“语音”中选云端识别和简体中文。如果启用了多个云端识别器，请确认优先级，测试时只启用目标识别器。
4. 使用不含个人信息的短句测试，例如“打开计算器”。语音识别可能产生费用。模型列表和保存操作均不代表语音连接已通过验证。

|服务|小时版|并发版|
|---|---|---|
|2.0|volc.seedasr.sauc.duration|volc.seedasr.sauc.concurrent|
|1.0|volc.bigasr.sauc.duration|volc.bigasr.sauc.concurrent|

当前支持新版单密钥、16 kHz 单声道 PCM16 和双向流式识别。旧版双凭据和端到端实时对话仍待接入。识别失败时检查资源 ID、密钥和网络连接。请勿在反馈中提交密钥、原始音频或识别内容。

协议见 [火山引擎流式识别文档](https://docs.volcengine.com/docs/doubao-voice/large-model-streaming-automatic-speech-recognition-api-1?lang=zh)。

## 豆包流式语音合成

在“服务商”里添加“豆包 · 流式语音合成”，填写新版语音控制台的 API 密钥。合成和识别使用各自的密钥记录，需要分别配置。合成资源为 `seed-tts-2.0`，预填音色 ID 为 `zh_female_vv_uranus_bigtts`，可改为账号已开通的其他 2.0 音色。

合成默认停用。启用并关闭静音模式后，选中该服务的语音会话会将朗读内容发送到豆包，包括操作提示和确认问题。服务可能收费。若已有其他合成服务，请先检查语音服务的启用状态和顺序。不要在涉及隐私的窗口中试用。

普通问答只有在首轮、未带屏幕文字、未执行操作、模型标记为非读屏回答且已形成完整句子时，才会尝试提前朗读。其他回答等定稿再朗读。停止播放会取消当前合成任务。不要把“流式语音识别 + 文本模型 + 流式语音合成”当作豆包端到端实时对话服务。

离线模拟覆盖分片输入、首段音频、错误会话、截断帧与取消。真实音色权限、发音效果、首音延迟和外放打断仍需实测。协议见[火山引擎双向流式合成文档](https://docs.volcengine.com/docs/doubao-voice/bidirectional-streaming-text-to-speech-websocket?lang=zh)。
