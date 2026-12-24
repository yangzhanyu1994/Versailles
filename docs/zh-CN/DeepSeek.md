# 设置 DeepSeek

1. 进入设置的服务商列表，添加 DeepSeek。核对地址为 `https://api.deepseek.com`。输入密钥后，停止输入约 0.8 秒会向该地址请求模型列表。编辑已有配置时，重新输入密钥也会触发查询。
2. 从返回列表选择模型。列表只反映接口返回的模型 ID，不能证明余额足够或每项能力可用。可手动刷新、输入 ID 或使用 Flash 和 Pro 快捷按钮。
3. 需要分析屏幕图片时选择 Flash（`deepseek-flash`）。Pro（`deepseek-v4-pro`）按纯文字配置。图片来自应用已有的屏幕上下文路径。选择 Flash 本身不会立即上传截图。
4. 选择思考强度并保存。默认沿用服务端设置，关闭会禁用思考，低、高和最高分别传入 low、high 和 max。切换模型后再次检查选项。
5. 此预设属于文本生成组。桌面操作仍需单独配置决策服务。

参考 [模型表](https://api-docs.deepseek.com/zh-cn/quick_start/pricing/)、[图像理解](https://api-docs.deepseek.com/zh-cn/guides/vision/)和[思考模式](https://api-docs.deepseek.com/zh-cn/guides/thinking_mode/)。
