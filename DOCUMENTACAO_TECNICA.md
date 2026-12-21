# SystemDataManager: Documentação Técnica

| | |
|---|---|
| Versão documentada | 0.3.0, com as alterações por publicar |
| Base | branch `main`, commit `21ab23c`, mais as alterações da secção "Por publicar" do `CHANGELOG.md` |
| Data | 2026-12-21 |
| Plataforma | macOS |
| Linguagem | Swift (Foundation e SwiftUI), sem dependências externas |
| Licença | MIT |

Este documento descreve o comportamento do código, incluindo o que **não** existe. As mensagens da aplicação são citadas tal como estão no código, que mistura português europeu e do Brasil.

## Índice

1. [Visão geral](#1-visão-geral)
2. [Arquitetura](#2-arquitetura)
3. [Categorias de limpeza](#3-categorias-de-limpeza)
4. [Segurança](#4-segurança)
5. [Linha de comandos (CLI)](#5-linha-de-comandos-cli)
6. [Automação com launchd](#6-automação-com-launchd)
7. [Interface gráfica (GUI)](#7-interface-gráfica-gui)
8. [Build e distribuição](#8-build-e-distribuição)
9. [Testes realizados](#9-testes-realizados)
10. [Limitações conhecidas](#10-limitações-conhecidas)
11. [Estrutura do repositório e como contribuir](#11-estrutura-do-repositório-e-como-contribuir)

---

## 1. Visão geral

### 1.1 O que faz e que problema resolve

O macOS agrupa em **Dados do Sistema** caches, registos, ficheiros temporários, artefactos de desenvolvimento e snapshots locais, sem indicar o que pode ser apagado. O SystemDataManager analisa um conjunto fixo de pastas do utilizador, indica quanto espaço é possível libertar e, só com um pedido explícito, apaga os itens elegíveis.

Existe em duas formas:

- **CLI**: análise, simulação, limpeza e automação periódica.
- **GUI** em SwiftUI: análise e limpeza com confirmação.

### 1.2 O que não faz

- Não limpa pastas do sistema (`/Library`, `/System`) nem de outros utilizadores.
- Não pede privilégios de administrador nem usa `sudo`.
- Não move itens para o Lixo: a remoção é **definitiva**.
- Não permite configurar pastas ou exclusões; não existe ficheiro de configuração.
- Não tem código de rede: não há telemetria nem atualizações automáticas.
- Não garante a redução de todo o valor de "Dados do Sistema"; só atua nas categorias da [secção 3](#3-categorias-de-limpeza).

### 1.3 Evolução

| Versão | Data | Principais alterações |
|---|---|---|
| **0.1.0** | 2026-03-22 | CLI com estado, simulação e limpeza; snapshots com token; automação por `launchd`; CI de compilação. |
| **0.2.0** | 2026-12-21 | Reforço da segurança: idades, exclusões, symlinks, Archives opcionais, validação de argumentos e códigos de saída. |
| **0.3.0** | 2026-12-21 | GUI SwiftUI, ícone, assinatura ad-hoc, itens ignorados separados dos erros, falhas agrupadas por causa e raízes em symlink. |
| **Por publicar** | | A automação não limpa ao instalar (`--run-now` opcional); raízes que apontem para pastas pessoais são recusadas; reinstalação a partir da cópia instalada; CLI para macOS 13 ou posterior; CI compila a GUI. |

Diferenças de comportamento mais relevantes:

| Aspeto | 0.1.0 | 0.2.0 | 0.3.0 |
|---|---|---|---|
| Idade mínima das caches | Nenhuma | 3 dias | 3 dias |
| Exclusões nas caches | Nenhuma | `com.apple.`, `CloudKit` | Acrescenta `familycircled`, `FamilyCircle` |
| Data ilegível | Tratada como antiga | Item ignorado | Item ignorado |
| Data de uma pasta | Só a da própria pasta | A mais recente da subárvore | A mais recente da subárvore |
| Xcode Archives | Sempre incluídos, ficheiro a ficheiro | Só com `--include-archives`, bundle inteiro | Igual a 0.2.0 |
| Argumentos inválidos | Ignorados | Rejeitados, código 2 | Rejeitados, código 2 |
| Itens sem permissão ou ilegíveis | Só parte era reportada, como erro | Reportados como erro | "Ignorados"; não alteram o código de saída |
| Pastas não removíveis (`sunlnk`) | Tentava apagar | Tentava apagar | Excluídas da análise |
| Conteúdo do `.app` | CLI | CLI | GUI |

A versão 0.2.0 corrigiu ainda um possível bloqueio na leitura da saída de processos externos (`runProcess`).

---

## 2. Arquitetura

### 2.1 Componentes

| Ficheiro | Função |
|---|---|
| `SystemDataManager.swift` | Toda a lógica de análise e limpeza, snapshots, automação e ponto de entrada da CLI. |
| `SystemDataManagerApp.swift` | GUI SwiftUI: aplicação, modelo de estado e vistas. |
| `build_app_dmg.sh` | Compila a CLI e a GUI, cria o `.app`, assina-o e gera o DMG. |
| `AppIcon.icns` | Ícone copiado para o `.app`. |
| `icon.png` | Imagem do ícone (1024 × 1024). Não é usada pelo script, e não existe script para gerar o `.icns` a partir dela. |

Não existe `Package.swift` nem projeto Xcode: a compilação usa `swiftc` diretamente.

### 2.2 Partilha de lógica entre CLI e GUI

A partilha é feita **em tempo de compilação**. O mesmo `SystemDataManager.swift` entra nos dois executáveis:

- **CLI**: compila só esse ficheiro. O código de topo lê os argumentos e chama `run(config:)`.
- **GUI**: compila os dois ficheiros com `-D GUI`. O bloco `#if !GUI` exclui a entrada da CLI e o ponto de entrada passa a ser `@main struct SystemDataManagerApp`.

```text
              SystemDataManager.swift
      makeTargets · scanTarget · processSnapshots
                 │                  │
         sem -D GUI                 com -D GUI
                 │                  │
         parseConfig / run     SystemDataManagerApp.swift
                 │             CleanerModel → ContentView
                 ▼                  ▼
            CLI (stdout/      SystemDataManager.app
            stderr, 0/1/2)
```

A GUI não executa a CLI nem lê a sua saída: chama diretamente `makeTargets`, `scanTarget`, `processSnapshots` e `format`. As regras de elegibilidade são, por isso, as mesmas.

### 2.3 Tipos principais

| Tipo | Papel |
|---|---|
| `Config` | Opções de execução e valores por omissão. |
| `CleanTarget` | Uma categoria: caminho, idade mínima, modo e prefixos excluídos. |
| `CleanMode` | Unidade de limpeza: `topLevelItems`, `regularFiles` ou `bundles(extension:)`. |
| `CleanResult` | Bytes, contagens, itens ignorados, pastas ilegíveis e falhas. |
| `SkippedItem`, `SkipReason` | Item não tocado e respetivo motivo. Não é um erro. |
| `UnreadableTarget` | Categoria cuja pasta não pôde ser lida ou foi recusada. |
| `RemovalFailure` | Item que devia ter sido apagado e continua no disco. |
| `SnapshotCleanResult` | Snapshots encontrados, elegíveis e apagados, e erros. |
| `CleanerModel` | Estado da GUI (`@MainActor`). |

### 2.4 Fluxo de análise e limpeza

Análise e limpeza usam a mesma função, `scanTarget`; só muda o parâmetro `dryRun`. Para cada categoria:

1. **Resolver a raiz** com `realpath`. Se não existir ou não for uma pasta, a categoria é omitida sem aviso.
2. **Validar a raiz** (`validateRoot`) e confirmar que pode ser listada. Se falhar, é registada em `unreadableTargets` e passa-se à categoria seguinte.
3. **Listar candidatos** (`itemsToClean`), aplicando ocultos, exclusões e idade mínima.
4. **Retirar itens protegidos** pelo sistema (`isSystemProtected`).
5. **Validar cada item** (`validateInsideRoot`) e **calcular o tamanho** (`sizeOfItem`). Em caso de falha, o item é ignorado.
6. Se for limpeza real, **validar de novo** e **apagar** (`removeItem`).
7. **Atualizar os resultados** e retirar dos ignorados o que entretanto desapareceu.

Os snapshots são tratados à parte, depois das pastas, por `processSnapshots`.

Pormenores da remoção:

- Se o conteúdo mudar durante a operação (`ENOENT` ou `ENOTEMPTY`), há até **três tentativas** no total, com nova validação entre elas.
- Um item que já não existe não conta como removido nem como erro.
- Se uma pasta for apagada só em parte, o espaço efetivamente libertado é contabilizado e a falha é registada.

---

## 3. Categorias de limpeza

### 3.1 Resumo

`N` é o valor dos dias de retenção (7 por omissão).

| Categoria | Caminho | Idade mínima | Unidade apagada | Por omissão |
|---|---|---|---|---|
| Caches do utilizador | `~/Library/Caches` | 3 dias (fixa) | Item de primeiro nível | Sim |
| Registos antigos | `~/Library/Logs` | `N` dias | Ficheiro regular, em qualquer nível | Sim |
| Xcode DerivedData | `~/Library/Developer/Xcode/DerivedData` | Nenhuma | Item de primeiro nível | Sim |
| Caches do Simulador | `~/Library/Developer/CoreSimulator/Caches` | Nenhuma | Item de primeiro nível | Sim |
| Ficheiros temporários | `NSTemporaryDirectory()` | 1 dia (fixa) | Item de primeiro nível | Sim |
| Xcode Archives | `~/Library/Developer/Xcode/Archives` | `max(N, 14)` dias | Bundle `.xcarchive` inteiro | **Não** |
| Snapshots APFS | Snapshots locais de `/` | CLI: `--snapshot-retention-days` (7); GUI: `N` | Snapshot | **Não** |

Não é possível desativar individualmente as cinco categorias incluídas por omissão.

### 3.2 Pormenores por categoria

- **Caches do utilizador**: única categoria com exclusões por nome (ver 3.4). `--retention-days` não altera os 3 dias.
- **Registos**: percorre subpastas, mas só apaga ficheiros regulares. As pastas que fiquem vazias permanecem. Com `N = 0`, todos os registos visíveis são elegíveis.
- **DerivedData** e **Caches do Simulador**: sem idade mínima, incluem dados em uso. Convém fechar o Xcode e o Simulador antes de limpar; o programa não verifica se estão abertos.
- **Ficheiros temporários**: usa a pasta temporária do utilizador atual, não `/tmp`.
- **Xcode Archives**: um `.xcarchive` é uma unidade indivisível, e os ficheiros soltos na pasta nunca são apagados. Os archives podem conter dSYMs necessários para interpretar relatórios de falhas de versões publicadas.
- **Snapshots APFS**: listados com `tmutil listlocalsnapshots /`. Só são considerados nomes no formato `com.apple.TimeMachine.<data>.local`; se a data for ilegível, o snapshot é contado mas nunca é elegível. São apagados com `tmutil deletelocalsnapshots <data>`.

### 3.3 Cálculo da idade

- Um item é elegível se a data de modificação for **anterior** ao instante atual menos a idade mínima, em blocos de 24 horas.
- Nas pastas e nos bundles conta a data **mais recente de toda a subárvore**, incluindo ficheiros ocultos: um único ficheiro recente protege a pasta inteira.
- Se alguma data não puder ser lida, o item é ignorado, nunca tratado como antigo.
- Nas categorias sem idade mínima, as datas não são consultadas.

### 3.4 Exclusões permanentes

Não existe opção para desativar estas exclusões.

| Exclusão | Âmbito | Critério |
|---|---|---|
| `com.apple.*` | Caches do utilizador | O nome começa por `com.apple.` |
| CloudKit | Caches do utilizador | O nome começa por `CloudKit` |
| FamilyCircle | Caches do utilizador | O nome começa por `familycircled` ou `FamilyCircle` |
| Itens não removíveis do sistema | Todas as pastas | Flags `SF_NOUNLINK`, `SF_IMMUTABLE`, `SF_APPEND` ou `SF_RESTRICTED` |
| Itens ocultos | Todas as pastas | Não são candidatos a limpeza |

Notas:

- A comparação de prefixos distingue maiúsculas de minúsculas e aplica-se só ao primeiro nível de `~/Library/Caches`.
- As flags são verificadas em cada item candidato, não em todo o conteúdo de uma pasta. O caso típico é o das pastas de serviços do macOS no diretório temporário, marcadas com `sunlnk`.
- Exclusões e itens protegidos são omitidos em silêncio: não surgem no resumo de ignorados.
- Um ficheiro oculto **dentro** de uma pasta elegível é apagado com ela.

---

## 4. Segurança

### 4.1 Proteções contra remoção acidental

| Mecanismo | CLI | GUI |
|---|---|---|
| Comportamento inicial | `--status`, só de leitura | Nenhuma ação até clicar em "Analisar" |
| Limpeza real | Exige `--clean` **e** `--no-dry-run` | Exige análise prévia e confirmação |
| Archives | `--include-archives` | Opção desligada por omissão |
| Apagar snapshots | `--include-snapshots` e token | Opção desligada por omissão e segunda confirmação |

A CLI **não faz perguntas interativas**: `--clean --no-dry-run` apaga de imediato.

### 4.2 Validação de raízes e symlinks

**Raiz da categoria.** Pode ser um link simbólico, por exemplo um `DerivedData` movido para um disco externo. É analisado e limpo o destino real. São recusados os seguintes destinos:

| Destino recusado | Mensagem |
|---|---|
| Volume inteiro (por exemplo, `/` ou a raiz de um disco externo) | "Ignorado: aponta para uma pasta não permitida" |
| Pasta que contenha a pasta pessoal (por exemplo, `/Users`) | "Ignorado: aponta para uma pasta não permitida" |
| A pasta pessoal, ou qualquer pasta dentro dela que não esteja em `~/Library/Caches`, `~/Library/Logs` ou `~/Library/Developer` | "Recusado: aponta para uma pasta pessoal (`caminho`)" |
| `Desktop`, `Documents`, `Downloads`, `Movies`, `Music`, `Pictures` ou `Public`, uma pasta dentro delas ou que as contenha, **mesmo que estejam noutro disco** através de um link | "Recusado: aponta para uma pasta pessoal (`caminho`)" |

Numa categoria recusada nada é listado nem apagado; as restantes prosseguem e o código de saída não muda. A regra abrange também pastas como `~/Developer`, `~/.ssh` ou `~/Library/Mobile Documents` (iCloud Drive).

As pastas são comparadas pela identidade no sistema de ficheiros (dispositivo e inode), e não pelo texto do caminho. Assim, cadeias de links, diferenças entre maiúsculas e minúsculas e caminhos equivalentes, como `/System/Volumes/Data/Users/…`, não contornam a validação. Se a identidade de uma pasta não puder ser lida, a categoria não é limpa.

> **Atenção:** as outras pastas fora da pasta pessoal são aceites, incluindo as de um disco externo. O programa não sabe se contêm dados pessoais: confirme que o link aponta para uma pasta só com dados da categoria.

**Itens.** A pasta que contém o item e o caminho resolvido do próprio item têm de ficar dentro da raiz. Consequências:

- um link de primeiro nível para fora da raiz é ignorado "por segurança";
- um link quebrado é ignorado por não poder ser lido;
- links no interior de uma pasta elegível não são validados um a um: ao apagar a pasta é removido o link, não o destino.

A validação é repetida imediatamente antes de apagar. Isto **reduz**, mas não elimina, a janela em que outro processo pode alterar o caminho. A idade não é reavaliada nesse momento.

### 4.3 Snapshots com confirmação

Na CLI, apagar snapshots exige o conjunto completo:

```bash
./SystemDataManager --clean --no-dry-run --include-snapshots \
  --confirm-snapshot-cleanup YES_DELETE_SNAPSHOTS
```

Se o token faltar ou estiver errado, e houver snapshots elegíveis, é apresentado "Remoção bloqueada por segurança." e nenhum é apagado. As restantes categorias **são limpas** e o bloqueio, por si só, não altera o código de saída.

O token é uma salvaguarda contra enganos, não um mecanismo de autenticação: o valor é público e consta da ajuda.

### 4.4 Itens ignorados e falhas

**Ignorados**: não foi possível ler ou validar o item. Nunca são apagados e não contam como erro.

| Motivo | Origem | Resumo apresentado |
|---|---|---|
| `fullDiskAccess` | `EPERM` | "por falta de permissão" |
| `permission` | `EACCES` | "por falta de permissão" |
| `unreadable` | Outros erros de leitura | "por não ser possível ler a data ou o conteúdo" |
| `unsafe` | Fora da raiz | "por segurança" |

**Falhas de remoção**: o item era elegível, mas continua no disco. Contam como erro.

| Origem | Texto |
|---|---|
| `EPERM` | "por bloqueio ou proteção do macOS" |
| `EACCES` | "por falta de permissão" |
| `EBUSY`, `ETXTBSY`, `ENOTEMPTY`, `ENOENT` | "por estar em uso" |
| `EROFS` | "por o disco ser só de leitura" |
| Outros | "por outro motivo" |

### 4.5 Acesso Total ao Disco

Se o macOS bloquear a leitura de uma pasta com `EPERM`, a categoria mostra "Não lido: falta Acesso Total ao Disco". O acesso é concedido em **Definições do Sistema › Privacidade e Segurança › Acesso Total ao Disco**:

- **GUI**: à aplicação `SystemDataManager.app`, que deve depois ser reaberta;
- **CLI**: ao Terminal, ou à aplicação de terminal usada.

O programa não pede nem verifica este acesso antecipadamente; deduz a sua falta a partir do erro. Conceder acesso ao Terminal abrange todos os comandos nele executados. Como a assinatura é ad-hoc, é preciso conceder de novo o acesso após instalar uma nova compilação da app.

O Acesso Total ao Disco não resolve erros `EACCES` nem permite apagar itens protegidos pelo sistema.

---

## 5. Linha de comandos (CLI)

### 5.1 Compilar

```bash
swiftc -target "$(uname -m)-apple-macosx13.0" SystemDataManager.swift -o SystemDataManager
```

### 5.2 Opções

**Ações** (se for indicada mais do que uma, vale a última):

| Opção | Efeito |
|---|---|
| `--status` | Mostra o espaço que pode ser limpo. É a ação por omissão. |
| `--clean` | Simula a limpeza; com `--no-dry-run`, apaga. |
| `--install-daemon` | Instala a automação, sem limpar de imediato. |
| `--uninstall-daemon` | Remove a automação e o binário instalado. |
| `--help`, `-h` | Mostra a ajuda e termina com código 0. |

**Modificadores:**

| Opção | Omissão | Valores | Efeito |
|---|---|---|---|
| `--dry-run` | Ativo | | Simula sem apagar. |
| `--no-dry-run` | | | Apaga de facto; só tem efeito com `--clean`. |
| `--retention-days N` | 7 | 0 a 36500 | Idade dos registos e dos Archives (mínimo de 14 nestes). |
| `--include-archives` | Desligado | | Inclui os Xcode Archives. |
| `--include-snapshots` | Desligado | | Inclui os snapshots APFS. |
| `--snapshot-retention-days N` | 7 | 0 a 36500 | Idade dos snapshots; só tem efeito com `--include-snapshots`. |
| `--confirm-snapshot-cleanup TOKEN` | Vazio | `YES_DELETE_SNAPSHOTS` | Autoriza apagar snapshots. |
| `--interval-hours N` | 24 | 1 a 8760 | Intervalo da automação; só tem efeito com `--install-daemon`. |
| `--run-now` | Desligado | | Executa uma limpeza **real** logo após instalar; só tem efeito com `--install-daemon`. |
| `--verbose` | Desligado | | Mostra cada item processado, ignorado ou falhado. |

Regras de interpretação:

- entre `--dry-run` e `--no-dry-run`, vale a última;
- os valores são separados por espaço; a forma `--opcao=valor` não é suportada;
- argumentos desconhecidos, valores em falta, não inteiros ou fora do intervalo terminam com código 2, antes de qualquer limpeza;
- opções válidas mas sem efeito na ação escolhida são aceites sem aviso.

Não existem `--version`, saída em JSON, nem opções para escolher categorias ou pastas.

### 5.3 Exemplos

```bash
# Ver o que pode ser libertado, item a item
./SystemDataManager --status --verbose

# Simular, incluindo Archives e snapshots
./SystemDataManager --clean --include-archives --include-snapshots

# Limpeza real com as opções por omissão
./SystemDataManager --clean --no-dry-run

# Limpeza real: registos e Archives com mais de 30 dias
./SystemDataManager --clean --no-dry-run --retention-days 30 --include-archives

# Limpeza real, incluindo snapshots com mais de 14 dias
./SystemDataManager --clean --no-dry-run --include-snapshots \
  --snapshot-retention-days 14 --confirm-snapshot-cleanup YES_DELETE_SNAPSHOTS

# Guardar os erros num ficheiro
./SystemDataManager --clean --no-dry-run 2> erros.log
```

### 5.4 Saída

Exemplo de uma simulação sem itens elegíveis:

```text
Simulação de limpeza concluída:
- Espaço analisado: Zero KB
- Espaço estimado para liberar: Zero KB
- Itens elegíveis: 0
- Itens não apagados: 0

Execute novamente com --clean --no-dry-run para apagar os arquivos.
```

- `stdout`: resumos, itens ignorados e categorias não lidas.
- `stderr`: argumentos inválidos, falhas de remoção, erros de snapshots e falhas da automação.
- Sem `--verbose`, cada causa de falha mostra até três caminhos. Com `--verbose`, é apresentada a lista completa.
- "Espaço analisado" refere-se só aos itens elegíveis, não ao tamanho total das pastas.

### 5.5 Códigos de saída

| Código | Significado | Situações |
|---|---|---|
| `0` | Sucesso | Inclui itens ignorados, categorias não lidas e snapshots bloqueados por falta de token. |
| `1` | Erros parciais | Falha ao remover um item, erro nos snapshots ou falha ao instalar ou remover a automação. |
| `2` | Argumento inválido | Argumento desconhecido, valor em falta ou inválido. |

Um código `0` não garante, portanto, que todas as categorias tenham sido lidas.

---

## 6. Automação com launchd

A automação é um **LaunchAgent** do utilizador, apesar do nome das opções (`daemon`). Corre na sessão do utilizador, sem privilégios de administrador, e só pode ser gerida pela CLI.

### 6.1 Instalar

```bash
./SystemDataManager --install-daemon --interval-hours 24 --retention-days 7
```

> **Atenção:** o agente executa limpezas **reais** (`--clean --no-dry-run`). Faça antes uma simulação.

A instalação **não limpa nada de imediato**: `RunAtLoad` está desligado e a primeira limpeza ocorre ao fim do primeiro intervalo. Para limpar também logo após instalar, acrescente `--run-now`:

```bash
./SystemDataManager --install-daemon --interval-hours 24 --run-now
```

`--run-now` não altera o plist: pede ao `launchd` uma única execução (`launchctl start`), em segundo plano, com as opções do agente. O resultado fica no registo. Não há limpeza no início de sessão, com ou sem esta opção.

A contagem do intervalo recomeça sempre que o agente é carregado, incluindo em cada início de sessão. Se as sessões durarem sempre menos do que o intervalo, a limpeza não chega a ocorrer; escolha nesse caso um valor menor em `--interval-hours`.

A instalação:

1. copia o executável para `~/Library/Application Support/SystemDataManager/SystemDataManager`, com permissões `755` (se o programa em execução já for essa cópia, não apaga nem copia);
2. escreve `~/Library/LaunchAgents/com.eduardo.systemdatamanager.plist`;
3. recarrega o agente com `launchctl unload` e `launchctl load`;
4. só com `--run-now`, inicia uma limpeza com `launchctl start`.

| Chave do plist | Valor |
|---|---|
| `Label` | `com.eduardo.systemdatamanager` |
| `ProgramArguments` | Binário, `--clean`, `--no-dry-run`, `--retention-days N` e, se pedido, `--include-archives` |
| `StartInterval` | Horas × 3600 |
| `RunAtLoad` | `false` |
| `StandardOutPath` | `~/Library/Logs/SystemDataManager.log` |
| `StandardErrorPath` | `~/Library/Logs/SystemDataManager.error.log` |

As opções de snapshots e `--verbose` **não** são transmitidas ao agente, e não há aviso: a automação nunca apaga snapshots.

### 6.2 Verificar, atualizar e desinstalar

Não existe opção para consultar o estado da automação. Pode usar-se:

```bash
launchctl list | grep com.eduardo.systemdatamanager
```

O agente usa uma cópia do binário. Execute de novo `--install-daemon`:

- **para mudar opções**, a partir de qualquer cópia, incluindo a instalada. O plist é reescrito por inteiro: indique todas as opções pretendidas, porque as omitidas voltam ao valor por omissão;
- **para atualizar a versão**, a partir do binário recém-compilado, que substitui a cópia instalada.

A origem e o destino são comparados pela identidade no sistema de ficheiros (dispositivo e inode), pelo que a cópia instalada é reconhecida também através de um link simbólico ou do `PATH`.

> Os agentes instalados com a versão 0.3.0 ou anterior mantêm `RunAtLoad` ativo, e limpam em cada início de sessão, até serem instalados de novo.

```bash
./SystemDataManager --uninstall-daemon
```

A desinstalação descarrega o agente e apaga o plist e a pasta em `Application Support`. Os registos em `~/Library/Logs` não são removidos. A mensagem "Automação removida." aparece mesmo que não estivesse instalada.

---

## 7. Interface gráfica (GUI)

### 7.1 Ecrã principal

A aplicação tem uma janela única, com largura fixa e quatro zonas:

1. **Disco**: espaço livre, capacidade e barra de ocupação do volume da pasta pessoal. Quando disponível, usa o valor que inclui espaço recuperável pelo macOS. É atualizado quando a app fica ativa e no fim de cada operação.
2. **Categorias**: nome, idade mínima e espaço de cada uma. A categoria em processamento mostra um indicador de atividade. Archives e snapshots só aparecem quando ativados.
3. **Opções**.
4. **Rodapé**: estado, avisos e botões "Analisar" e "Limpar…".

### 7.2 Opções

| Opção | Omissão | Notas |
|---|---|---|
| Dias de retenção | 7 | Inteiro de 0 a 36500. Aplica-se aos registos, aos Archives (mínimo de 14 dias) e aos snapshots. |
| Incluir Xcode Archives | Desligado | |
| Incluir snapshots APFS (Time Machine) | Desligado | Exige uma segunda confirmação ao limpar. |

Um valor de retenção inválido mostra uma mensagem a vermelho e desativa "Analisar". **Alterar qualquer opção anula a análise** e obriga a repeti-la. As opções não são guardadas entre execuções.

Ao contrário da CLI, a GUI usa o mesmo valor de retenção para registos e snapshots.

### 7.3 Fluxo Analisar e Limpar

```text
Inicial ──Analisar──► A analisar… ──► Analisado ──Limpar…──► Confirmação
   ▲                                      │                      │
   └────── alterar uma opção ─────────────┘        (há snapshots elegíveis?)
                                                      sim │       │ não
                                              2.ª confirmação     │
                                                          ▼       ▼
                                                       A limpar… ──► Concluído
```

1. **Analisar** executa uma simulação em todas as categorias, sem bloquear a interface.
2. **Limpar…** só fica ativo se houver itens ou snapshots elegíveis.
3. A confirmação indica o número de itens e o espaço aproximado, avisa que a ação não pode ser anulada e recomenda fechar o Xcode e o Simulador.
4. Se houver snapshots elegíveis, surge um segundo alerta com três opções: "Cancelar", "Limpar sem apagar snapshots" e "Apagar snapshots". Cancelar neste ponto cancela toda a limpeza.
5. Após a limpeza, é preciso analisar de novo para voltar a limpar.

A limpeza **volta a percorrer as pastas**; não usa a lista da análise. O que é apagado pode diferir ligeiramente do valor confirmado se, entretanto, os ficheiros mudarem ou atingirem a idade mínima.

### 7.4 Mensagens

| Situação | Texto |
|---|---|
| Inicial | "Analise para ver o espaço que pode libertar." |
| Em curso | "A analisar…" ou "A limpar…" |
| Análise com resultados | "Pode libertar X." |
| Análise sem resultados | "Não há nada para limpar." |
| Fim da limpeza | "Limpeza concluída: X libertados." |
| Categoria não lida | Por exemplo, "Não lido: falta Acesso Total ao Disco" |

Nos snapshots, a análise mostra "elegíveis de encontrados" (por exemplo, "2 de 5") e a limpeza mostra o número de apagados ou "Não apagados". O espaço que ocupam não é apresentado.

**Erros agrupados.** As falhas surgem numa linha por causa, por exemplo "2 itens não apagados por falta de permissão". Ao clicar, abre-se "O que falhou", com até três caminhos por causa e os erros de snapshots.

**Itens ignorados.** Têm um resumo separado. Ao clicar, abre-se a lista completa com o motivo de cada um e, se aplicável, a indicação sobre o Acesso Total ao Disco.

### 7.5 O que a GUI não tem

- Lista dos itens elegíveis antes de apagar (use `--status --verbose` na CLI).
- Escolha individual das categorias base.
- Botão para cancelar uma operação em curso.
- Gestão da automação.
- Tradução para outros idiomas.

---

## 8. Build e distribuição

### 8.1 Requisitos

| Requisito | Pormenor |
|---|---|
| macOS | CLI e GUI: **13 ou posterior** (alvo de compilação; na GUI, também `LSMinimumSystemVersion`). |
| Arquitetura | **Apple Silicon** (`arm64`) no artefacto atual. |
| Ferramentas | Compilador Swift (Xcode ou Command Line Tools), `codesign` e `hdiutil`. |

- O script usa o mesmo alvo para a CLI e a GUI: `$(uname -m)-apple-macosx13.0`. Sem alvo explícito, o `swiftc` exigiria a versão do macOS da máquina de compilação.
- **Não é gerado um binário universal**, por decisão: a CLI não é incluída no DMG e quem a usa compila-a no próprio Mac, onde `uname -m` escolhe a arquitetura certa; um binário universal obrigaria a compilar duas vezes e a juntar os resultados com `lipo`. A CLI também compila para `x86_64`, mas nunca foi testada num Mac Intel.
- Para confirmar a versão mínima (campo `minos`):

```bash
vtool -show-build SystemDataManager
```

### 8.2 `build_app_dmg.sh`

```bash
zsh build_app_dmg.sh
open dist/SystemDataManager.app
```

O script pára no primeiro erro (`set -euo pipefail`) e:

1. compila a CLI para a raiz do projeto, com alvo macOS 13.0;
2. recria `dist/SystemDataManager.app` e copia o ícone;
3. compila a GUI com `-O -parse-as-library -D GUI` e alvo macOS 13.0;
4. escreve o `Info.plist` (identificador `com.eduardo.systemdatamanager`, versão `0.3.0`, região `pt-PT`);
5. assina o `.app` com assinatura ad-hoc e verifica-a;
6. cria um DMG comprimido (UDZO, HFS+) com a app e um atalho para `/Applications`.

| Resultado | Conteúdo |
|---|---|
| `SystemDataManager` | CLI |
| `dist/SystemDataManager.app` | GUI; não inclui a CLI |
| `dist/SystemDataManager.dmg` | Imagem de instalação |
| `dist/dmg-stage/` | Pasta intermédia, que não é apagada no fim |

Todos estão no `.gitignore`. A versão está escrita diretamente no script e tem de ser atualizada à mão.

### 8.3 Assinatura, Gatekeeper e notarização

A assinatura **ad-hoc** (`codesign --sign -`) permite verificar a integridade do bundle, mas não identifica o autor. Não há Developer ID, *hardened runtime*, *entitlements* nem App Sandbox. O DMG não é assinado.

A app **não está notarizada**. A notarização exige um certificado Developer ID, só disponível com a inscrição paga no Apple Developer Program; uma conta gratuita não o permite. Em consequência:

- `spctl` avalia a app como `rejected`, resultado esperado sem notarização;
- numa cópia descarregada da Internet, o Gatekeeper bloqueia a primeira abertura;
- para a autorizar, tente abri-la uma vez e use depois **Definições do Sistema › Privacidade e Segurança › Abrir na mesma**. Faça-o apenas se confiar na origem do ficheiro;
- uma app compilada localmente não recebe normalmente a marca de quarentena, pelo que abre sem este passo.

Se existir no futuro uma conta paga, será preciso assinar com Developer ID e *hardened runtime*, submeter com `notarytool` e anexar o resultado com `stapler`. **Nada disto existe no script atual.**

### 8.4 Integração contínua

`.github/workflows/ci.yml` corre em cada push para `main` e em cada pull request, em `macos-latest`. Compila a CLI e a GUI num único job, com o mesmo alvo do `build_app_dmg.sh`, mas sem `-O`, para ser mais rápido. Não executa testes, não gera o DMG e não publica versões.

---

## 9. Testes realizados

O repositório **não contém testes automatizados** nem registo de testes manuais anteriores. Os resultados abaixo são verificações pontuais feitas para este documento, em 2026-12-21, no macOS 27.3 (`arm64`) com Swift 6.4.4. A limpeza real foi exercitada chamando `scanTarget` sobre ficheiros fictícios numa pasta temporária. As verificações da automação usaram uma pasta pessoal fictícia e um `launchctl` simulado, que só registava os argumentos.

| Verificação | Resultado |
|---|---|
| Compilação da CLI e da GUI | Sem erros nem avisos |
| `--status` e `--clean` sem outras opções | Código 0; nada apagado |
| Argumento desconhecido, valor em falta, não inteiro ou fora do intervalo | Código 2 |
| `--clean --no-dry-run --status` e `--no-dry-run --dry-run` | Vale a última opção |
| Pasta antiga | Apagada |
| Pasta antiga com um ficheiro oculto recente | Mantida |
| Item oculto de primeiro nível | Mantido |
| Prefixos `com.apple.`, `CloudKit`, `FamilyCircle`, `familycircled` | Excluídos |
| Link para fora da raiz | Ignorado por segurança; destino intacto |
| Link quebrado | Ignorado |
| Pasta sem permissão de leitura | Ignorada, sem erro |
| Ficheiro bloqueado e subpasta só de leitura | Não apagados; falhas agrupadas por causa |
| Archives | Só o `.xcarchive` antigo foi apagado; ficheiro solto mantido |
| Registos | Só o ficheiro antigo foi apagado; pasta vazia mantida |
| Raiz em symlink para outra pasta | Destino limpo |
| Raiz para `/`, pasta pessoal ou `/Users` | Recusada |
| Raiz em symlink para a pasta pessoal, `Desktop`, `Documents` (e subpasta), `Downloads`, `Movies`, `Music`, `Pictures`, `Public`, `Developer`, `.ssh`, `Library/Preferences` | Recusada; ficheiros intactos |
| O mesmo por cadeia de links, por `documents` em minúsculas e por `/System/Volumes/Data/…` | Recusada; ficheiros intactos |
| `Documents` movida para outro disco e raiz em symlink para ela | Recusada; ficheiros intactos |
| Raiz em symlink para uma pasta de teste externa e para um volume exFAT (imagem de disco) | Aceite; só o conteúdo do destino foi apagado |
| `--install-daemon` | `RunAtLoad` a `false`, `StartInterval` correto, sem `launchctl start`; nada apagado |
| `--install-daemon --run-now` | Mesmo `RunAtLoad`; um único `launchctl start`, depois de `load` |
| `--install-daemon` a partir da cópia instalada (caminho direto, link simbólico ou `PATH`) | Código 0; binário intacto (mesmo inode), plist atualizado e agente recarregado. O código anterior apagava o binário e terminava com código 1 (caminho direto e `PATH`) |
| `--install-daemon` a partir de outro binário | A cópia instalada é substituída |
| Listagem de snapshots | Executada sem erros; não havia snapshots |
| `build_app_dmg.sh` de ponta a ponta | App e DMG gerados |
| `.app` gerada em `dist/` | Assinatura ad-hoc válida, `arm64`, mínimo macOS 13.0 |
| CLI gerada pelo script (`vtool -show-build`) | `arm64`, mínimo macOS 13.0 |
| CLI compilada para `x86_64` | Mínimo macOS 13.0; `--help` executado com o Rosetta |
| Comandos de compilação da CI, executados localmente | Sem erros |

**Não foi verificado:**

- remoção real de snapshots;
- instalação, execução e remoção do LaunchAgent no `launchd` real;
- interação com a GUI (só a compilação);
- limpeza real de `DerivedData` num disco externo físico (só a análise);
- execução em macOS 13 a 26 ou em Macs Intel;
- estado das execuções de CI e das versões publicadas no GitHub.

---

## 10. Limitações conhecidas

**Limpeza**

- A remoção é definitiva e não há histórico do que foi apagado, além da saída da CLI.
- O tamanho das pastas **não inclui ficheiros ocultos**, embora sejam apagados com elas; o valor pode ficar abaixo do real.
- O espaço livre pode não aumentar exatamente no valor indicado, por exemplo devido a clones APFS ou a snapshots que retenham os dados.
- Uma raiz em symlink para uma pasta com dados pessoais fora da pasta pessoal, por exemplo num disco externo, só é recusada nos casos indicados em [4.2](#42-validação-de-raízes-e-symlinks).
- Não há bloqueio entre processos: a CLI, a GUI e o agente podem limpar ao mesmo tempo.
- Não se verifica se uma aplicação está a usar os ficheiros.

**Snapshots**

- Só são considerados os snapshots locais do Time Machine em `/`.
- O espaço ocupado não é indicado.
- A remoção pode exigir privilégios que o programa não pede; nesse caso é reportado um erro.

**Automação**

- As opções de snapshots são ignoradas sem aviso.
- O intervalo recomeça em cada início de sessão; com sessões mais curtas do que o intervalo, a limpeza não ocorre.
- Os registos do agente não têm rotação própria.

**Distribuição e qualidade**

- App não notarizada e DMG não assinado.
- Sem binário universal: cada compilação serve só a arquitetura da máquina.
- Sem testes automatizados; a CI só verifica a compilação.
- A única tag presente no repositório local é `v0.1.0`.
- Mensagens da CLI com português europeu e do Brasil misturados.

---

## 11. Estrutura do repositório e como contribuir

### 11.1 Estrutura

```text
SystemDataManager/
├── .github/
│   ├── ISSUE_TEMPLATE/          Formulários de erro e de sugestão
│   ├── PULL_REQUEST_TEMPLATE.md
│   └── workflows/ci.yml         Compilação da CLI e da GUI
├── .gitattributes
├── .gitignore
├── AppIcon.icns                 Ícone da app
├── CHANGELOG.md                 Histórico de versões
├── CONTRIBUTING.md              Guia de contribuição
├── DOCUMENTACAO_TECNICA.md      Este documento
├── LICENSE                      MIT
├── README.md                    Guia de utilização
├── SystemDataManager.swift      Lógica partilhada e CLI
├── SystemDataManagerApp.swift   GUI
├── build_app_dmg.sh             Build, assinatura e DMG
└── icon.png                     Imagem do ícone
```

### 11.2 Fluxo de contribuição

1. Crie uma branch a partir de `main`.
2. Faça alterações pequenas e objetivas.
3. Compile **a CLI e a GUI**, como faz a CI:

   ```bash
   swiftc -target "$(uname -m)-apple-macosx13.0" \
     SystemDataManager.swift -o SystemDataManager
   mkdir -p build
   swiftc -parse-as-library -D GUI -target "$(uname -m)-apple-macosx13.0" \
     SystemDataManager.swift SystemDataManagerApp.swift -o build/SystemDataManagerApp
   ```

4. Valide com `--status --verbose` e `--clean --dry-run`. Teste remoções reais apenas com dados fictícios.
5. Atualize `README.md`, `CHANGELOG.md` e este documento quando fizer sentido.
6. Abra um pull request com a descrição, o impacto, os riscos e a forma de validação.

### 11.3 Onde alterar

| Objetivo | Local |
|---|---|
| Acrescentar uma categoria | `CleanCategory` e `makeTargets`; na GUI, `title` e `symbol` |
| Alterar exclusões das caches | `protectedCachePrefixes` |
| Alterar a idade mínima das caches | `userCachesMinAgeDays` |
| Acrescentar uma opção à CLI | `Config`, `parseConfig` e `printHelp`; se for relevante para a automação, `makeLaunchAgentPlist` |
| Alterar validações | `validateRoot`, `cleanableHomeFolders`, `personalFolders`, `validateInsideRoot`, `isSystemProtected` |
| Publicar uma versão | `Info.plist` em `build_app_dmg.sh`, `CHANGELOG.md` e `README.md` |

### 11.4 Princípios a preservar

- Simulação por omissão e remoção apenas com pedido explícito.
- Em caso de dúvida (data, permissão ou caminho), ignorar o item; nunca apagar.
- Regras de limpeza só em `SystemDataManager.swift`, para que a CLI e a GUI não divirjam.
- Itens ignorados e falhas reais mantêm-se separados.
