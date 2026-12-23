# Modelos que vão dentro do app

## ImpressaoDaVoz.mlpackage (14 MB)

O timbre de uma fala em 192 números, para conferir frase por frase quem está falando (`App/Motor/ImpressaoVoz.swift`).

- Modelo: CAM++, da 3D-Speaker (Alibaba), versão `speech_campplus_sv_zh_en_16k-common_advanced`, licença Apache 2.0
  (`LICENCA-Apache-2.0.txt`). Origem: https://modelscope.cn/models/iic/speech_campplus_sv_zh_en_16k-common_advanced
- Conversão para Core ML: projeto Senko, da Narcotic Software (licença MIT, `LICENCA-MIT-Senko.txt`,
  https://github.com/narcotic-sh/senko), arquivo `camplusplus_batch16.mlpackage` do pacote `senko` 0.2.2 no PyPI.
- Mudança feita aqui: saiu o ReLU do fim, que o modelo original não tem e que apagava metade dos números. Conferido rodando
  o arquivo operação por operação contra o modelo original em PyTorch: semelhança de 0,99999.
- Entrada: 16 janelas de 150 quadros por 80 faixas mel (conta do Kaldi, sem a média de cada faixa). Saída: 16 por 192.

Os workflows compilam para `vendor-modelos/ImpressaoDaVoz.mlmodelc` antes de gerar o projeto (`project.yml` copia a pasta
para dentro do app).

## Código adaptado do FluidAudio

`App/Motor/Nemotron.swift` traz contas adaptadas do FluidAudio, © 2025 Fluid Inference, também Apache 2.0:
https://github.com/FluidInference/FluidAudio. O modelo que ele roda não fica aqui: o app baixa do Hugging Face.
