# Teste do separador de vozes

`testar-vozes.yml` roda, num Mac do GitHub, os mesmos arquivos do app (`Nemotron.swift`, `ImpressaoVoz.swift`,
`Conferencia.swift`) com os modelos de verdade, em conversas com o gabarito de quem fala:

- `montada-telefone`: homem e mulher, ela com som de telefone, com muitas respostas curtas;
- `montada-quatro`: quatro pessoas;
- `reuniao-dois-homens`: 30 s de uma reunião de verdade.

O resultado sai na página da execução, em "Annotations": quantas pessoas o app achou e quantas falas ficaram com a pessoa errada,
só com o modelo e com a conferência.

As vozes são do AMI Meeting Corpus (https://groups.inf.ed.ac.uk/ami/corpus/), licença CC BY 4.0, nos trechos que vêm com os
testes do pyannote.audio. As duas "montadas" são recortes desses trechos postos em outra ordem.
