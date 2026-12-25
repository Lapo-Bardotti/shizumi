<p align="center">
  <img src="../site/public/img/apple-touch-icon.png" width="112" alt="">
</p>

<h1 align="center">Shizumi</h1>

<p align="center">Um jeito mais quieto de cuidar do seu dia: tarefas, cronograma, projetos e dinheiro num só app para Mac.</p>

<p align="center">
  <a href="https://shizumi.app">Site</a> ·
  <a href="README.md">Documentação</a> ·
  <a href="CONTRIBUTING.md">Contribuir</a> ·
  <a href="../README.md">English</a>
</p>

![Início: a saudação, o foco de hoje, o cronograma e a caixa de entrada](../site/public/img/pt/tela-inicio.webp)

A documentação do projeto é em inglês. Esta página resume o README principal.

## Funções

- **Início** com até três prioridades, uma caixa de entrada para anotações rápidas e o que vem a seguir.
- **Atividades** em lista ou quadro, com visões salvas, dependências e desfazer em cada mudança.
- **Cronograma** que planeja o trabalho em volta dos horários ocupados das suas agendas e avisa quando a semana não fecha.
- **Projetos** com entregáveis, marcos, arquivos, notas e riscos.
- **Financeiro**, opcional: contratos, pagamentos, parcelas, contas recorrentes e lembretes.
- **Foco**: pomodoro e respiração guiada.
- **Clientes**, opcional: um [portal web](../portal/) onde cada cliente acompanha só o que você publica.
- **Assistente**, opcional: um modelo local ou um provedor à sua escolha. Ele sugere; nada muda até você confirmar.
- **GitHub**, opcional: commits e pull requests ligados às tarefas.
- Dados num arquivo SQLite no seu Mac. Sem conta.
- Inglês e português do Brasil.

## Requisitos

- macOS 26 ou mais novo
- Swift 6.2 ou mais novo para compilar (as Command Line Tools bastam)

## Compilar

```sh
git clone https://github.com/Lapo-Bardotti/shizumi.git
cd shizumi
make run
```

O comando monta `app/build/Shizumi.app` e abre num perfil de dados separado, "dev".

## Licença

[AGPL-3.0](../LICENSE). O nome, o logo e as pinturas do Shizumi têm todos os direitos reservados. A lista completa do
que fica fora da AGPL está no [README principal](../README.md#license).
