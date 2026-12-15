# yuai-crystal

Crystal C-FFI host bindings (`libyuai`) and `yuai-codegen-crystal` plugin for [Yuai](https://github.com/yuai-design/yuai).

## Usage

```sh
# Build the Crystal codegen plugin
shards build yuai-codegen-crystal

# Generate Crystal structs & Provider modules from any .yuai or .ybc file
yuai codegen app.yuai --plugin ./bin/yuai-codegen-crystal
```
