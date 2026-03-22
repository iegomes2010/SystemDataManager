# SystemDataManager (Swift)

![CI](https://github.com/iegomes2010/SystemDataManager/actions/workflows/ci.yml/badge.svg)
![Release](https://img.shields.io/github/v/release/iegomes2010/SystemDataManager)

Utilitário para macOS que ajuda a reduzir parte de **Dados do Sistema** limpando caches, logs, temporários e snapshots APFS locais (opcional), com automação via `launchd`.

## Versao atual

- `0.1.0`
- changelog em `CHANGELOG.md`
- versionamento semantico (SemVer)

## O que ele limpa
- `~/Library/Caches`
- `~/Library/Logs` (arquivos antigos)
- `~/Library/Developer/Xcode/DerivedData`
- `~/Library/Developer/Xcode/Archives` (antigos)
- `~/Library/Developer/CoreSimulator/Caches`
- Diretório temporário (`NSTemporaryDirectory`)
- Snapshots APFS locais do Time Machine (opcional e com confirmação extra)

## Compilar
```bash
cd "/Volumes/SSD_KING1TB/15- PROJETOS PROGRAMACAO/SystemDataManager"
swiftc SystemDataManager.swift -o SystemDataManager
```

## Uso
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

Executar limpeza real com snapshots (exige token de segurança):
```bash
./SystemDataManager --clean --no-dry-run --include-snapshots --snapshot-retention-days 7 --confirm-snapshot-cleanup YES_DELETE_SNAPSHOTS
```

Instalar automação para rodar a cada 24h:
```bash
./SystemDataManager --install-daemon --interval-hours 24 --retention-days 7
```

Remover automação:
```bash
./SystemDataManager --uninstall-daemon
```

## Observações
- Nem todo valor de “Dados do Sistema” é limpável automaticamente.
- A remoção de snapshots pode exigir permissões administrativas dependendo da configuração do macOS/Time Machine.
- Em alguns casos, conceder permissões extras (ex.: Acesso Total ao Disco) pode ser necessário para limpar tudo que estiver no seu usuário.
