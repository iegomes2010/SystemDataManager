# Changelog

Todas as mudanças relevantes deste projeto passam a ser documentadas aqui.

O formato segue a ideia de Keep a Changelog e o versionamento usa SemVer.

## [0.3.1] - 2026-12-21

### Added
- Opção `--run-now`: com `--install-daemon`, executa também uma limpeza real logo após a instalação.

### Changed
- A ferramenta de linha de comandos passa a ser compilada para macOS 13 ou posterior, tal como a app; antes exigia a versão do macOS da máquina de compilação. Continua a ser compilada só para a arquitetura dessa máquina.
- O CI passa a compilar também a interface gráfica.

### Fixed
- `--install-daemon` executado a partir da cópia já instalada deixa de apagar o próprio binário: atualiza só a configuração e recarrega o agente.
- `--install-daemon` passa a funcionar quando o comando é encontrado através do `PATH`.

### Security
- `--install-daemon` deixa de limpar de imediato e em cada início de sessão (`RunAtLoad` desligado): a primeira limpeza acontece ao fim do primeiro intervalo. Quem já tinha a automação instalada deve instalá-la de novo.
- Categorias que sejam links simbólicos para pastas pessoais (ex.: `DerivedData` para `~/Documents`) passam a ser recusadas, com uma mensagem que indica o destino. Os destinos em discos externos continuam a ser aceites.
- A recusa da pasta pessoal deixa de poder ser contornada por um caminho equivalente, como `/System/Volumes/Data/Users/…`.

## [0.3.0] - 2026-12-21

### Added
- Interface gráfica SwiftUI para macOS 13 ou posterior (`SystemDataManagerApp.swift`): estado do disco, espaço a libertar por categoria, botões "Analisar" e "Limpar" com confirmação antes de apagar.
- Opções na interface para Xcode Archives e snapshots APFS (ambas desligadas por omissão; os snapshots exigem uma confirmação extra) e para os dias de retenção.

### Changed
- `build_app_dmg.sh` passa a gerar o `.app` e o DMG com a interface gráfica; o `.app` deixa de conter a ferramenta de linha de comandos.
- `SystemDataManager.swift` partilha a lógica de limpeza com a interface gráfica. As opções da linha de comandos não mudam.
- Itens sem permissão ou ilegíveis passam a "ignorados", com um resumo próprio (detalhe com `--verbose`), e deixam de causar o código de saída `1`. Só contam como erro as falhas reais de remoção e as de snapshots.
- `familycircled` e `FamilyCircle` passam a ser sempre excluídos de `~/Library/Caches`.
- Categorias bloqueadas pelo macOS mostram uma mensagem curta: "Não lido: falta Acesso Total ao Disco".

### Fixed
- As pastas de serviços do macOS no diretório temporário, que o sistema não deixa apagar (flag `sunlnk`), deixam de ser contadas como itens a limpar; antes geravam mais de uma centena de erros em cada limpeza.
- Itens que desaparecem durante a limpeza deixam de contar como erro ou como ignorados.
- As falhas de remoção são resumidas por causa, na app e na linha de comandos (lista completa com `--verbose`), e o espaço libertado inclui as pastas apagadas só em parte.
- `DerivedData` e `Archives` que sejam links simbólicos (ex.: para um disco externo) passam a ser lidos; antes falhavam mesmo com permissão. São recusados destinos que sejam um volume inteiro, a pasta pessoal ou uma pasta que a contenha.

## [0.2.0] - 2026-12-21

### Added
- Opção `--include-archives` para incluir os Xcode Archives na limpeza: cada `.xcarchive` é apagado inteiro, com idade mínima de `max(retention-days, 14)` dias.
- Códigos de saída documentados: `0` sucesso, `1` erros parciais, `2` argumento inválido.

### Changed
- Os Xcode Archives deixam de ser limpos por omissão; passam a exigir `--include-archives`.
- `~/Library/Caches`: só são limpos itens com pelo menos 3 dias; `com.apple.*` e `CloudKit` são sempre excluídos.
- Argumentos desconhecidos ou com valores inválidos passam a ser rejeitados (código de saída `2`), em vez de ignorados.
- Erros de leitura/permissão passam a ser reportados em `stderr`.

## [0.1.0] - 2026-03-22

### Added
- Utilitário Swift para limpeza de caches, logs, temporários e snapshots APFS.
- Modos de status, limpeza simulada e limpeza real.
- Instalação e remoção de automação via `launchd`.
- Documentação inicial, `LICENSE` e `.gitattributes`.
- Workflow de CI para compilação básica no GitHub Actions.

