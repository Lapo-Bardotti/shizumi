<h1 align="center">
  <img src="../site/public/img/pt/banner.webp" alt="Shizumi: um dia mais quieto começa aqui. Tarefas, agenda, projetos e finanças num só app para Mac.">
</h1>

<p align="center">O Shizumi mostra o que importa hoje e deixa o resto à mão.<br>É grátis, de código aberto, e seus dados ficam no seu Mac.</p>

<p align="center">
  <a href="#baixar"><b>Baixar</b></a> ·
  <a href="https://shizumi.app">Site</a> ·
  <a href="README.md">Documentação</a> ·
  <a href="CONTRIBUTING.md">Contribuir</a> ·
  <a href="../README.md">English</a>
</p>

![Início: a saudação, o foco de hoje, o cronograma e a caixa de entrada](../site/public/img/pt/tela-inicio.webp)

A documentação do projeto é em inglês. Esta página resume o README principal.

## Baixar

Grátis, para macOS 26 ou mais novo em Apple Silicon. Depois disso, o Shizumi se atualiza sozinho.

**Terminal** (recomendado: o macOS abre o app sem o aviso da primeira vez)

```sh
curl -fL -o ~/Downloads/Shizumi.dmg "$(curl -fsSL https://api.github.com/repos/Lapo-Bardotti/shizumi/releases/latest | grep -o 'https://[^"]*\.dmg')" && open ~/Downloads/Shizumi.dmg
```

Depois, arraste o Shizumi para a pasta Aplicativos.

**Navegador**: pegue o `.dmg` na [versão mais recente](https://github.com/Lapo-Bardotti/shizumi/releases/latest).

<details>
<summary>O macOS diz que o Shizumi não foi aberto?</summary>

O Shizumi é assinado, mas não é notarizado pela Apple. Por isso o macOS barra as cópias que vêm do
navegador. Pode barrar duas vezes: primeiro o `.dmg`, depois o app.

1. Clique em **OK**, não em **Mover para o Lixo**.
2. Abra **Ajustes do Sistema › Privacidade e Segurança**, desça até **Segurança** e clique em **Abrir Mesmo Assim**.
3. Confirme com a senha ou o Touch ID. Se nada abrir, abra de novo.

</details>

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
