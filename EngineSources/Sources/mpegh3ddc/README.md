# mpegh3ddc

使用 Python 3.10+ 和 NumPy 解码 MPEG-H 3D Audio。以下命令在仓库根目录执行。

```sh
tool=EngineSources/Sources/mpegh3ddc
input=Tests/Fixtures/MPEGH/inp/sine_1khz_cicp6.mhas
mkdir -p build
"$tool/mpegh3ddc" "$input"
"$tool/mpegh3ddc" "$input" --cicp 19 -o build/native-render
```

省略 `-o` 时只检查封装。导出时须指定尚不存在的目标目录。默认输出自主解码后的 `core-mix.wav`，支持的输入还可输出声床和对象分轨。另行提供兼容后端时，可用 `--backend` 做参考验证。随附模型数据及许可证见 [models](models)。
