# Ollama Model loading and unloading

## Load model *just and example, not implementing, even in future*

If an empty prompt is provided, the model will be loaded into memory.

```shell
curl http://localhost:11434/api/generate -d '{
  "model": "llama3.2"
}'
```

## Unload model

If an empty prompt is provided and the `keep_alive` parameter is set to `0`, a model will be unloaded from memory.

```shell
curl http://localhost:11434/api/generate -d '{
  "model": "llama3.2",
  "keep_alive": 0
}'
```
