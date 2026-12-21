# Changelog

Todas as mudanças relevantes deste projeto passam a ser documentadas aqui.

O formato segue a ideia de Keep a Changelog e o versionamento usa SemVer.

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

