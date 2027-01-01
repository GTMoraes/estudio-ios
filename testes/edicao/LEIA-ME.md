# Teste de "Gravar edição"

`rodar.sh` compila os arquivos do app que gravam edições (`Edicao.swift`, `FundoDesfocado.swift`, `ConversorVideo.swift`,
`Animacao.swift`, `ExtratorAudio.swift`, sem mudar uma linha) como programa de Mac (Mac Catalyst, por causa do UIKit), cria
vídeos de quatro cores, grava edições e confere o que saiu:

- o fundo desfocado, direto nos três formatos de quadro (SDR 8 bits, HDR 10 bits e BGRA): a parte do vídeo tem de sair byte a
  byte igual, e as barras, com o vídeo mais escuro;
- cada enquadramento, com trechos de formatos diferentes; o espaço vazio entre trechos; "Cada trecho";
- "Tamanho final" com ruído, o pior caso para o codificador;
- GIF e WebP animado; o som em WAV, M4A e no caminho do MP3, com o volume de um trecho pela metade.

`apoio.swift` tem só o que falta para compilar sem o resto do app (os codificadores em C são de mentira).
