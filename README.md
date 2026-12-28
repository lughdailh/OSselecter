# OSselecter

Selector de sistemes macOS per a la barra de menús. Escrit en Swift i AppKit per a Macs amb Apple Silicon i macOS 13 o posterior. Versió experimental.

## Compilació i proves

Amb Xcode o les eines de línia d’ordres de Swift i Python 3 disponibles, executa des de l’arrel del projecte

```sh
./scripts/build.sh
./scripts/test-read-only.sh
open build/OSselecter.app
```

Per instal·lar-lo, copia manualment `build/OSselecter.app` a Aplicacions sense substituir cap còpia existent. La signatura és local (ad hoc), sense Developer ID ni notarització. Si macOS bloqueja l’app, mantén les proteccions activades.

## Ús

- Obre **OS** a la barra de menús. El primer inici incorpora els sistemes APFS muntats amb rol System i versió de macOS llegible. La detecció no garanteix que el Mac pugui arrencar-los.
- A **Afegeix un sistema**, tria un sistema detectat o el seu volum de sistema muntat. **Gestiona la llista** permet canviar el nom visible o treure una entrada. Les preferències són locals i identifiquen cada sistema per UUID. Treure’l de la llista no modifica el disc.
- En afegir un altre sistema, pots preparar un ZIP o deixar-ho per més tard. Per a entrades existents, fes servir **Gestiona la llista → Prepara ZIP**. Tria explícitament una carpeta del volum Data muntat i desbloquejat del mateix grup APFS, com ara l’Escriptori o Descàrregues. El programa comprova la signatura, descomprimeix una còpia temporal i compara el contingut abans de desar `OSselecter.zip`. Rebutja un fitxer existent. Si s’interromp l’escriptura, comprova si ha quedat un ZIP parcial.
- Quan arrenquis l’altre macOS, descomprimeix el ZIP, llegeix `README.txt` i copia l’app a Aplicacions si vols. El ZIP no té signatura pròpia. No hi ha cap marcador ni execució automàtica. Només **Obre a l’inici de sessió** demana a SMAppService activar o desactivar l’inici per a l’usuari del sistema actual.

## Canvi del disc d’arrencada

Desa la feina abans de seleccionar **Reinicia a…**. Revisa el volum, l’UUID i la versió. **Canvia i reinicia** sol·licita autorització nativa i canvia el disc predeterminat de manera persistent. Per tornar, selecciona el sistema anterior. La preparació del ZIP és independent.

OSselecter torna a comprovar el dispositiu i l’UUID després de l’autorització, just abans de `bless --setBoot`. Si falla l’autorització o no pot confirmar el resultat amb `bless --getBoot`, obre **Disc d’arrencada** d’Apple i no demana el reinici. Comprova-hi el disc perquè el canvi pot haver-se aplicat. El reinici normal via System Events pot requerir permís d’automatització o quedar cancel·lat. Això no desfà un canvi ja aplicat. L’app no desa credencials ni altera sudoers o les polítiques de seguretat.

## Diagnòstic de lectura

```sh
app=build/OSselecter.app/Contents/MacOS/OSselecter
"$app" --list
"$app" --dry-run "<UUID del sistema de destí>"
```

La llista conté identificadors, noms i rutes locals. No publiquis la sortida. El test comprova la signatura, rebutja el sistema actiu i un UUID desconegut, valida els altres sistemes disponibles i compara el disc predeterminat abans i després. Sense un segon sistema, omet el cas positiu. No prova l’autorització, el canvi real, el reinici, la interfície ni l’inici de sessió.

## Llicència

[MIT](LICENSE)
