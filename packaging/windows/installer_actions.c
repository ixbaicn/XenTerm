/*
 * Immediate Windows Installer custom actions for the XenTerm per-machine MSI.
 *
 * The MSI itself stays declarative: it uses the system-declared installation
 * directories (ProgramFiles64Folder, ProgramMenuFolder, DesktopFolder) and the
 * Windows Installer Environment table for the optional PATH entry. This small
 * native helper only covers the two decisions Windows Installer cannot express
 * on its own, without hardcoding any absolute path:
 *
 *   RestoreInstallLocation
 *     Reads the directory this product recorded on a previous install/upgrade
 *     (HKLM\SOFTWARE\XenTerm InstallLocation), or - for an upgrade from an MSI
 *     that only registered the directory in Add/Remove Programs - the old
 *     product's Uninstall\<ProductCode>\InstallLocation value. It writes the
 *     result to the public INSTALLFOLDER property before costing, so upgrades,
 *     repair and "Change" keep a user-chosen directory instead of falling back
 *     to the Program Files default. A command-line INSTALLFOLDER always wins.
 *
 *   PreserveForeignPath
 *     The MSI Environment table appends the install directory to the system
 *     PATH and removes exactly that value on uninstall. It has no record of
 *     ownership, so if the directory was already on PATH before this installer
 *     ran, an uninstall would remove an entry it never added. This action runs
 *     before InstallValidate: when the planned PATH component would claim a
 *     pre-existing foreign entry (and no previous XenTerm install owns it), it
 *     sets the component absent, leaving the user's PATH untouched. Repair and
 *     upgrade keep ownership when the entry is already ours.
 *
 * Both actions only read registry values and adjust the MSI session; Windows
 * Installer still performs every file, registry and environment write and its
 * own transactional rollback. Build with the repository's MSVC toolchain:
 *
 *   cl /nologo /LD /O2 /W4 /WX /MT /DUNICODE /D_UNICODE /std:c11 \
 *      installer_actions.c /link msi.lib advapi32.lib
 *
 * This file is compiled by apps/xenterm/tool/package_windows_installer.ps1.
 */
/* Windows Vista is the minimum: CompareStringOrdinal (used for PATH entry
 * comparison) needs the declarations guarded by these version macros. */
#ifndef WINVER
#define WINVER 0x0600
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0600
#endif
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <msi.h>
#include <msiquery.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

/* Product identity; kept in sync with packaging/windows/main.wxs. */
#define XENTERM_REGISTRY_KEY L"SOFTWARE\\XenTerm"
#define INSTALL_LOCATION_VALUE L"InstallLocation"
#define PATH_OWNED_VALUE L"CommandLinePath"
#define PATH_COMPONENT L"CommandLinePath"
#define ENVIRONMENT_KEY L"SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment"
#define UNINSTALL_KEY_PREFIX L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\"

/* Reads a property into a newly allocated string; NULL when unset or empty. */
static wchar_t *read_property(MSIHANDLE install, const wchar_t *name)
{
    DWORD length = 0;
    wchar_t empty[1] = {0};
    UINT result = MsiGetPropertyW(install, name, empty, &length);
    if (result == ERROR_SUCCESS && length == 0) {
        return NULL;
    }
    if (result != ERROR_MORE_DATA && result != ERROR_SUCCESS) {
        return NULL;
    }
    wchar_t *value = (wchar_t *)calloc((size_t)length + 1, sizeof(wchar_t));
    if (value == NULL) {
        return NULL;
    }
    ++length;
    if (MsiGetPropertyW(install, name, value, &length) != ERROR_SUCCESS || value[0] == 0) {
        free(value);
        return NULL;
    }
    return value;
}

/* Reads a REG_SZ/REG_EXPAND_SZ value in one registry view; NULL when absent. */
static wchar_t *read_registry_string(HKEY root, const wchar_t *subkey, const wchar_t *name, REGSAM view)
{
    HKEY key = NULL;
    if (RegOpenKeyExW(root, subkey, 0, KEY_READ | view, &key) != ERROR_SUCCESS) {
        return NULL;
    }
    DWORD type = 0;
    DWORD bytes = 0;
    wchar_t *value = NULL;
    LONG status = RegQueryValueExW(key, name, NULL, &type, NULL, &bytes);
    if (status == ERROR_SUCCESS && (type == REG_SZ || type == REG_EXPAND_SZ) && bytes >= sizeof(wchar_t)) {
        value = (wchar_t *)calloc((size_t)bytes + 1, sizeof(wchar_t));
        if (value != NULL) {
            DWORD read = bytes;
            if (RegQueryValueExW(key, name, NULL, &type, (BYTE *)value, &read) != ERROR_SUCCESS || value[0] == 0) {
                free(value);
                value = NULL;
            }
        }
    }
    RegCloseKey(key);
    return value;
}

/* The installer itself writes under the 64-bit view; older packages may not,
 * so every read falls back to the 32-bit view. */
static wchar_t *read_registry_string_any_view(HKEY root, const wchar_t *subkey, const wchar_t *name)
{
    wchar_t *value = read_registry_string(root, subkey, name, KEY_WOW64_64KEY);
    if (value == NULL) {
        value = read_registry_string(root, subkey, name, KEY_WOW64_32KEY);
    }
    return value;
}

/* Reads a REG_DWORD value in either registry view. */
static BOOL read_registry_dword(HKEY root, const wchar_t *subkey, const wchar_t *name, DWORD *out)
{
    for (int attempt = 0; attempt < 2; ++attempt) {
        REGSAM view = attempt == 0 ? KEY_WOW64_64KEY : KEY_WOW64_32KEY;
        HKEY key = NULL;
        if (RegOpenKeyExW(root, subkey, 0, KEY_READ | view, &key) != ERROR_SUCCESS) {
            continue;
        }
        DWORD type = 0;
        DWORD data = 0;
        DWORD bytes = sizeof(data);
        LONG status = RegQueryValueExW(key, name, NULL, &type, (BYTE *)&data, &bytes);
        RegCloseKey(key);
        if (status == ERROR_SUCCESS && type == REG_DWORD) {
            *out = data;
            return TRUE;
        }
    }
    return FALSE;
}

/* Expands environment variables, strips quotes/slashes and normalises the
 * separators so two spellings of the same directory compare equal. */
static wchar_t *normalize_directory(const wchar_t *input)
{
    if (input == NULL || input[0] == 0) {
        return NULL;
    }
    DWORD capacity = ExpandEnvironmentStringsW(input, NULL, 0);
    if (capacity == 0) {
        return NULL;
    }
    wchar_t *value = (wchar_t *)calloc((size_t)capacity, sizeof(wchar_t));
    if (value == NULL) {
        return NULL;
    }
    DWORD written = ExpandEnvironmentStringsW(input, value, capacity);
    if (written == 0 || written > capacity) {
        free(value);
        return NULL;
    }
    size_t length = wcslen(value);
    if (length >= 2 && value[0] == L'"' && value[length - 1] == L'"') {
        memmove(value, value + 1, (length - 2) * sizeof(wchar_t));
        length -= 2;
        value[length] = 0;
    }
    while (length > 3 && (value[length - 1] == L'\\' || value[length - 1] == L'/')) {
        value[--length] = 0;
    }
    for (size_t index = 0; index < length; ++index) {
        if (value[index] == L'/') {
            value[index] = L'\\';
        }
    }
    return value;
}

/* TRUE when one of the ';'-separated PATH entries names the directory. */
static BOOL path_contains_directory(const wchar_t *path, const wchar_t *directory)
{
    if (path == NULL || path[0] == 0 || directory == NULL || directory[0] == 0) {
        return FALSE;
    }
    wchar_t *copy = _wcsdup(path);
    if (copy == NULL) {
        return FALSE;
    }
    BOOL found = FALSE;
    wchar_t *cursor = NULL;
    for (wchar_t *entry = wcstok_s(copy, L";", &cursor); entry != NULL && !found;
         entry = wcstok_s(NULL, L";", &cursor)) {
        wchar_t *normalized = normalize_directory(entry);
        if (normalized == NULL) {
            continue;
        }
        if (CompareStringOrdinal(normalized, -1, directory, -1, TRUE) == CSTR_EQUAL) {
            found = TRUE;
        }
        free(normalized);
    }
    free(copy);
    return found;
}

/* Reads InstallLocation from the old product's Add/Remove Programs key. */
static wchar_t *directory_from_previous_products(const wchar_t *product_codes)
{
    if (product_codes == NULL || product_codes[0] == 0) {
        return NULL;
    }
    wchar_t *copy = _wcsdup(product_codes);
    if (copy == NULL) {
        return NULL;
    }
    wchar_t *result = NULL;
    wchar_t *cursor = NULL;
    for (wchar_t *code = wcstok_s(copy, L";", &cursor); code != NULL && result == NULL;
         code = wcstok_s(NULL, L";", &cursor)) {
        while (*code == L' ' || *code == L'\t') {
            ++code;
        }
        size_t length = wcslen(code);
        while (length > 0 && (code[length - 1] == L' ' || code[length - 1] == L'\t')) {
            code[--length] = 0;
        }
        if (length == 0) {
            continue;
        }
        size_t needed = wcslen(UNINSTALL_KEY_PREFIX) + length + 1;
        wchar_t *subkey = (wchar_t *)calloc(needed, sizeof(wchar_t));
        if (subkey == NULL) {
            continue;
        }
        wcscpy_s(subkey, needed, UNINSTALL_KEY_PREFIX);
        wcscat_s(subkey, needed, code);
        wchar_t *value = read_registry_string_any_view(HKEY_LOCAL_MACHINE, subkey, INSTALL_LOCATION_VALUE);
        free(subkey);
        if (value != NULL) {
            result = normalize_directory(value);
            free(value);
        }
    }
    free(copy);
    return result;
}

/*
 * Scheduled After="AppSearch" in both sequences, condition "NOT INSTALLFOLDER".
 * An explicit command-line INSTALLFOLDER therefore always wins; otherwise the
 * previous installation directory (this product's own stable registry value,
 * then the legacy Add/Remove Programs value of the product being upgraded) is
 * restored so repair, Change and major upgrades keep the custom directory.
 */
__declspec(dllexport) UINT __stdcall RestoreInstallLocation(MSIHANDLE install)
{
    wchar_t *current = read_property(install, L"INSTALLFOLDER");
    if (current != NULL) {
        free(current);
        return ERROR_SUCCESS;
    }

    wchar_t *restored = NULL;
    wchar_t *previous = read_property(install, L"PREVIOUSINSTALLFOLDER");
    if (previous != NULL) {
        restored = normalize_directory(previous);
        free(previous);
    }
    if (restored == NULL) {
        wchar_t *product_codes = read_property(install, L"WIX_UPGRADE_DETECTED");
        restored = directory_from_previous_products(product_codes);
        free(product_codes);
    }
    if (restored != NULL) {
        /* Best effort: this also runs on uninstall, where aborting the
         * removal would be worse than resolving the default directory. */
        MsiSetPropertyW(install, L"INSTALLFOLDER", restored);
        free(restored);
    }
    return ERROR_SUCCESS;
}

/*
 * Scheduled Before="InstallValidate" in InstallExecuteSequence.
 *
 * Cases:
 *   - the PATH component is not being installed now: nothing to do;
 *   - it is already installed by this product (repair/Change): MSI owns the
 *     entry, keep it;
 *   - a previous XenTerm install owns the same directory: ownership migrates
 *     to the new package;
 *   - the directory is already on the system PATH but no XenTerm install owns
 *     it: do not let the Environment table claim a foreign entry. The
 *     component is planned absent, so neither install nor uninstall touches
 *     the existing PATH value.
 */
__declspec(dllexport) UINT __stdcall PreserveForeignPath(MSIHANDLE install)
{
    INSTALLSTATE installed = INSTALLSTATE_UNKNOWN;
    INSTALLSTATE action = INSTALLSTATE_UNKNOWN;
    if (MsiGetComponentStateW(install, PATH_COMPONENT, &installed, &action) != ERROR_SUCCESS) {
        return ERROR_SUCCESS;
    }
    if (action != INSTALLSTATE_LOCAL || installed == INSTALLSTATE_LOCAL) {
        return ERROR_SUCCESS;
    }

    wchar_t *raw_target = read_property(install, L"INSTALLFOLDER");
    if (raw_target == NULL) {
        return ERROR_SUCCESS;
    }
    wchar_t *target = normalize_directory(raw_target);
    free(raw_target);
    if (target == NULL) {
        return ERROR_SUCCESS;
    }

    /* Ownership recorded by a previous version of this package? */
    DWORD owned = 0;
    BOOL owned_here = FALSE;
    if (read_registry_dword(HKEY_LOCAL_MACHINE, XENTERM_REGISTRY_KEY, PATH_OWNED_VALUE, &owned) && owned == 1) {
        wchar_t *previous = read_registry_string_any_view(HKEY_LOCAL_MACHINE, XENTERM_REGISTRY_KEY,
                                                          INSTALL_LOCATION_VALUE);
        if (previous != NULL) {
            wchar_t *normalized_previous = normalize_directory(previous);
            free(previous);
            if (normalized_previous != NULL) {
                owned_here = CompareStringOrdinal(target, -1, normalized_previous, -1, TRUE) == CSTR_EQUAL;
                free(normalized_previous);
            }
        }
    }

    BOOL foreign = FALSE;
    if (!owned_here) {
        wchar_t *machine_path = read_registry_string(HKEY_LOCAL_MACHINE, ENVIRONMENT_KEY, L"Path",
                                                     KEY_WOW64_64KEY);
        foreign = path_contains_directory(machine_path, target);
        free(machine_path);
    }

    if (foreign) {
        /* Return="check" in main.wxs: if the component cannot be planned
         * absent, abort instead of letting the Environment table claim (and
         * later delete) a PATH entry this product never added. */
        if (MsiSetComponentStateW(install, PATH_COMPONENT, INSTALLSTATE_ABSENT) != ERROR_SUCCESS) {
            free(target);
            return ERROR_INSTALL_FAILURE;
        }
    }
    free(target);
    return ERROR_SUCCESS;
}
