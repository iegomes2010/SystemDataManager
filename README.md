# SystemDataManager (Swift)

![CI](https://github.com/iegomes2010/SystemDataManager/actions/workflows/ci.yml/badge.svg)
![Release](https://img.shields.io/github/v/release/iegomes2010/SystemDataManager)

Utilitário para macOS que ajuda a reduzir parte de **Dados do Sistema** limpando caches, logs, temporários e snapshots APFS locais (opcional), com automação via `launchd`. Pode ser usado pela linha de comandos ou por uma interface gráfica SwiftUI.

## Versao atual

- `0.3.0`
- changelog em `CHANGELOG.md`
- versionamento semantico (SemVer)

## O que ele limpa
- `~/Library/Caches` (só itens com pelo menos 3 dias; `com.apple.*`, `CloudKit`, `familycircled` e `FamilyCircle` são sempre excluídos)
- `~/Library/Logs` (arquivos antigos)
- `~/Library/Developer/Xcode/DerivedData`
- `~/Library/Developer/CoreSimulator/Caches`
- Diretório temporário (`NSTemporaryDirectory`)
- `~/Library/Developer/Xcode/Archives` (opcional, só com `--include-archives`; cada `.xcarchive` é apagado inteiro, com idade mínima de `max(retention-days, 14)` dias)
- Snapshots APFS locais do Time Machine (opcional e com confirmação extra)

## Compilar
```bash
cd "/Volumes/SSD_KING1TB/15- PROJETOS PROGRAMACAO/SystemDataManager"
swiftc -target "$(uname -m)-apple-macosx13.0" SystemDataManager.swift -o SystemDataManager
```

O binário funciona em macOS 13 ou posterior, na arquitetura do Mac onde é compilado. Sem `-target`, o `swiftc` exigiria a versão do macOS da máquina de compilação.

## Interface gráfica
Requer macOS 13 ou posterior. Para compilar a app e gerar o DMG:
```bash
zsh build_app_dmg.sh
open dist/SystemDataManager.app
```

O script cria `dist/SystemDataManager.app` e `dist/SystemDataManager.dmg`, e compila também a ferramenta de linha de comandos na raiz do projeto.

Para compilar só o executável da interface:
```bash
mkdir -p build
swiftc -parse-as-library -D GUI -target "$(uname -m)-apple-macosx13.0" SystemDataManager.swift SystemDataManagerApp.swift -o build/SystemDataManagerApp
```

Como usar:
1. **Analisar** calcula o espaço que cada categoria pode libertar, sem apagar nada.
2. **Limpar** fica disponível depois da análise e pede confirmação antes de apagar. Alterar uma opção obriga a analisar de novo.

Opções:
- **Dias de retenção** (7 por omissão): aplica-se aos registos, aos Xcode Archives (mínimo de 14 dias) e aos snapshots.
- **Incluir Xcode Archives**: desligado por omissão.
- **Incluir snapshots APFS**: desligado por omissão; exige uma segunda confirmação. O macOS não indica o espaço que ocupam, por isso é mostrado apenas o número de snapshots.

A automação com `launchd` continua disponível apenas na linha de comandos.

## Uso da linha de comandos
Ver o que pode ser liberado (sem apagar):
```bash
./SystemDataManager --status --verbose
```

Ver status incluindo snapshots:
```bash
./SystemDataManager --status --include-snapshots --snapshot-retention-days 7
```

Simular limpeza:
```bash
./SystemDataManager --clean --dry-run --retention-days 7
```

Simular limpeza incluindo snapshots:
```bash
./SystemDataManager --clean --dry-run --include-snapshots --snapshot-retention-days 7
```

Executar limpeza real (arquivos):
```bash
./SystemDataManager --clean --no-dry-run --retention-days 7
```

Executar limpeza real incluindo Xcode Archives antigos:
```bash
./SystemDataManager --clean --no-dry-run --retention-days 30 --include-archives
```

Executar limpeza real com snapshots (exige token de segurança):
```bash
./SystemDataManager --clean --no-dry-run --include-snapshots --snapshot-retention-days 7 --confirm-snapshot-cleanup YES_DELETE_SNAPSHOTS
```

Instalar automação para rodar a cada 24h:
```bash
./SystemDataManager --install-daemon --interval-hours 24 --retention-days 7
```

A instalação **não** limpa nada de imediato: a primeira limpeza real acontece ao fim do primeiro intervalo. A contagem recomeça em cada início de sessão, por isso convém escolher um intervalo mais curto do que a duração habitual da sessão. Para executar também uma limpeza real logo após instalar:
```bash
./SystemDataManager --install-daemon --interval-hours 24 --retention-days 7 --run-now
```

Se instalou a automação com a versão 0.3.0 ou anterior, volte a instalá-la com o binário novo: a configuração antiga limpa ao instalar e em cada início de sessão.

Para mudar as opções, execute de novo `--install-daemon` com todas as opções pretendidas, a partir de qualquer cópia do programa, incluindo a instalada. Para atualizar a versão instalada, use o binário recém-compilado.

Remover automação:
```bash
./SystemDataManager --uninstall-daemon
```

Se a automação for instalada com `--include-archives`, a opção é passada também às execuções agendadas.

## Códigos de saída
- `0`: sucesso.
- `1`: concluído com erros parciais (ex.: falha ao remover um item).
- `2`: argumento inválido ou desconhecido (argumentos desconhecidos são rejeitados, em vez de ignorados).

Os erros são reportados em `stderr`, pelo que podem ser separados da saída normal:
```bash
./SystemDataManager --clean --no-dry-run 2> erros.log
```

## Itens ignorados
Itens sem permissão, com data ou conteúdo ilegível, ou que apontem para fora da pasta esperada são ignorados: nunca são apagados e não contam como erro. São apresentados num resumo (ex.: "3 itens ignorados por falta de permissão"); para ver quais são, use `--verbose` ou clique no resumo na interface gráfica.

As pastas que o macOS marca como não removíveis (ex.: as dos seus serviços no diretório temporário) não entram na análise nem na limpeza. Itens que desaparecem durante a limpeza também não contam como erro. As falhas reais são resumidas por causa (ex.: "2 itens não apagados por falta de permissão").

"Não lido: falta Acesso Total ao Disco" significa que o macOS bloqueou a pasta. Conceda o acesso em Definições do Sistema › Privacidade e Segurança: à app, ou ao Terminal no caso da linha de comandos. A app tem assinatura ad-hoc, por isso é preciso voltar a conceder o acesso depois de instalar uma nova compilação.

Se `DerivedData` ou `Archives` forem links simbólicos (ex.: para um disco externo), é analisada e limpa a pasta de destino. São recusados, sem apagar nada, os destinos que sejam:
- um volume inteiro ou uma pasta que contenha a pasta pessoal;
- a pasta pessoal ou qualquer pasta dentro dela (Secretária, Documentos, Transferências, projetos, etc.), exceto dentro de `~/Library/Caches`, `~/Library/Logs` e `~/Library/Developer`;
- Secretária, Documentos, Transferências, Filmes, Música, Imagens ou Pública, mesmo que tenham sido movidas para outro disco.

A categoria mostra então, por exemplo, "Recusado: aponta para uma pasta pessoal (~/Documents)". Outras pastas num disco externo são aceites: confirme que o link aponta para uma pasta só com dados do Xcode.

## Observações
- Nem todo valor de “Dados do Sistema” é limpável automaticamente.
- A remoção de snapshots pode exigir permissões administrativas dependendo da configuração do macOS/Time Machine.
- Em alguns casos, conceder permissões extras (ex.: Acesso Total ao Disco) pode ser necessário para limpar tudo que estiver no seu usuário.
