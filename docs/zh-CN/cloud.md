# 中文云端服务配置与验证

## 面壁智能

在“服务商”中选择“面壁智能（ModelBest）”，核对地址 `https://api.modelbest.cn/v1`。输入密钥后自动请求模型列表，也可手填模型 ID。选择 MiniCPM5 可使用文字问答，选择 MiniCPM-V 可在原有屏幕上下文流程中使用图片。模型列表不代表账号有足够余额或对应调用额度。仅为文档列出的视觉型号开启图片输入，切换到未知型号后仅发送文字。

若自行部署了 MiniCPM，请选择“兼容 OpenAI 的服务”，填写自己的服务地址和模型 ID。该路径使用自部署服务的凭据。以上均为文本生成服务，不能代替决策服务。

协议见 [MiniCPM 文本模型说明](https://github.com/OpenBMB/MiniCPM/) 和 [视觉 API](https://github.com/OpenBMB/MiniCPM-o/blob/main/docs/api.md)。

## 豆包流式语音识别

1. 在“服务商”中添加“豆包 · 流式语音识别”。初始为停用状态。
2. 使用新版豆包语音控制台的 API Key。资源 ID 填在模型栏。默认是 2.0 小时版，请根据实际开通情况选择。这里的列表是客户端内置的资源选项，无法查询账号是否已开通。
3. 确认愿意将录音发送到豆包后，开启该项并保存。在“语音”中选云端识别和简体中文。如果启用了多个云端识别器，请确认优先级，测试时只启用目标识别器。
4. 使用不含个人信息的短句测试，例如“打开计算器”。语音识别可能产生费用。模型列表和保存操作均不代表语音连接已通过验证。

|服务|小时版|并发版|
|---|---|---|
|2.0|volc.seedasr.sauc.duration|volc.seedasr.sauc.concurrent|
|1.0|volc.bigasr.sauc.duration|volc.bigasr.sauc.concurrent|

当前支持新版单密钥、16 kHz 单声道 PCM16 和双向流式识别。旧版双凭据、语音合成和端到端实时对话仍待接入。识别失败时检查资源 ID、密钥和网络连接。请勿在反馈中提交密钥、原始音频或识别内容。

协议见 [火山引擎流式识别文档](https://docs.volcengine.com/docs/doubao-voice/large-model-streaming-automatic-speech-recognition-api-1?lang=zh)。
