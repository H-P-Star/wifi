/* Small Win64 GUI launcher. The working PowerShell UI runs without a console.
 * Imports are linked by build_launcher.py; no C runtime or SDK is required.
 */
typedef unsigned short W;
typedef unsigned int U32;
typedef unsigned long long U64;
typedef void *Handle;
#define WINAPI __attribute__((ms_abi))
#ifdef WIFI_OWN_TEST
#define IMPORT
#else
#define IMPORT extern
#endif
typedef struct {
    U32 cb; W *reserved; W *desktop; W *title;
    U32 x,y,width,height,xchars,ychars,fill,flags;
    unsigned short show,reserved2; unsigned char *data;
    Handle input,output,error;
} StartupInfo;
typedef struct { Handle process,thread; U32 processId,threadId; } ProcessInfo;
IMPORT U32 (WINAPI *pGetModuleFileNameW)(Handle,W*,U32);
IMPORT U32 (WINAPI *pGetSystemDirectoryW)(W*,U32);
IMPORT U32 (WINAPI *pGetFileAttributesW)(const W*);
IMPORT W* (WINAPI *pGetCommandLineW)(void);
IMPORT W** (WINAPI *pCommandLineToArgvW)(const W*,int*);
IMPORT Handle (WINAPI *pLocalFree)(Handle);
IMPORT int (WINAPI *pCreateProcessW)(const W*,W*,Handle,Handle,int,U32,Handle,const W*,StartupInfo*,ProcessInfo*);
IMPORT int (WINAPI *pCloseHandle)(Handle);
IMPORT U32 (WINAPI *pWaitForSingleObject)(Handle,U32);
IMPORT int (WINAPI *pGetExitCodeProcess)(Handle,U32*);
IMPORT void (WINAPI *pExitProcess)(U32);
IMPORT int (WINAPI *pMessageBoxW)(Handle,const W*,const W*,U32);

typedef struct { int tray,resume,restore,restoreExit; } Options;
static U32 length(const W *s) { U32 n=0; while(s[n]) ++n; return n; }
static int equal(const W *a,const W *b) {
    while(*a && *a==*b) { ++a; ++b; } return *a==*b;
}
static int append(W *out,U32 capacity,U32 *used,const W *text) {
    U32 n=length(text);
    if (*used+n>=capacity) return 0;
    for (U32 i=0;i<n;++i) out[(*used)++]=text[i];
    out[*used]=0; return 1;
}
int WifiOwnParseOptions(int argc,W **argv,Options *options) {
    options->tray=options->resume=options->restore=options->restoreExit=0;
    for (int i=1;i<argc;++i) {
        if (equal(argv[i],(const W*)L"--tray")) options->tray=1;
        else if (equal(argv[i],(const W*)L"--resume")) options->resume=1;
        else if (equal(argv[i],(const W*)L"--restore")) options->restore=1;
        else if (equal(argv[i],(const W*)L"--restore-exit")) options->restore=options->restoreExit=1;
        else return 0;
    }
    return !(options->resume && options->restore) && !(options->tray && (options->resume || options->restore));
}
/* All paths are quoted and passed directly to CreateProcessW, never cmd.exe. */
int WifiOwnBuildCommand(const W *exe,const W *system,W *app,W *script,W *command,U32 capacity,const Options *options) {
    U32 folder=length(exe),a=0,s=0,c=0;
    while(folder && exe[folder-1]!='\\' && exe[folder-1]!='/') --folder;
    if (!folder || folder+10>=capacity) return 0;
    app[0]=script[0]=command[0]=0;
    for(U32 i=0;i<folder;++i) script[s++]=exe[i];
    script[s]=0;
    if (!append(script,capacity,&s,(const W*)L"Start.ps1")) return 0;
    if (!append(app,capacity,&a,system) || !append(app,capacity,&a,(const W*)L"\\WindowsPowerShell\\v1.0\\powershell.exe")) return 0;
    if (!append(command,capacity,&c,(const W*)L"\"") || !append(command,capacity,&c,app) ||
        !append(command,capacity,&c,(const W*)L"\" -NoLogo -NoProfile -STA -ExecutionPolicy Bypass -File \"") ||
        !append(command,capacity,&c,script) || !append(command,capacity,&c,(const W*)L"\"")) return 0;
    if (options->tray && !append(command,capacity,&c,(const W*)L" -Tray")) return 0;
    if (options->resume && !append(command,capacity,&c,(const W*)L" -ResumeStart")) return 0;
    if (options->restore && !append(command,capacity,&c,(const W*)L" -RestoreSession")) return 0;
    if (options->restoreExit && !append(command,capacity,&c,(const W*)L" -ExitAfterRestore")) return 0;
    return 1;
}
static W exePath[32768],systemPath[32768],appPath[32768],scriptPath[32768],commandLine[32768];
static StartupInfo startup;
static ProcessInfo process;
static void fail(const W *message) {
    pMessageBoxW(0,message,(const W*)L"WifiOwn",0x10);
    pExitProcess(1);
}
void WINAPI WifiOwnEntry(void) {
    int argc=0;
    W **argv=pCommandLineToArgvW(pGetCommandLineW(),&argc);
    Options options;
    if(!argv || !WifiOwnParseOptions(argc,argv,&options))
        fail((const W*)L"Неизвестные параметры запуска WifiOwn.");
    pLocalFree(argv);
    U32 n=pGetModuleFileNameW(0,exePath,32768);
    U32 m=pGetSystemDirectoryW(systemPath,32768);
    if(!n || n>=32768 || !m || m>=32768 ||
       !WifiOwnBuildCommand(exePath,systemPath,appPath,scriptPath,commandLine,32768,&options))
        fail((const W*)L"Не удалось определить путь к приложению.");
    if(pGetFileAttributesW(scriptPath)==0xffffffffU)
        fail((const W*)L"Рядом с WifiOwn.exe отсутствует Start.ps1. Распакуй весь архив в одну папку.");
    startup.cb=sizeof(startup);
    if(!pCreateProcessW(appPath,commandLine,0,0,0,0x08000000U,0,0,&startup,&process))
        fail((const W*)L"Не удалось запустить встроенный Windows PowerShell. Для диагностики открой Debug.cmd.");
    pCloseHandle(process.thread);
    if(pWaitForSingleObject(process.process,1500)==0) {
        U32 code=0;
        if(pGetExitCodeProcess(process.process,&code) && code)
            fail((const W*)L"WifiOwn завершилась с ошибкой запуска. Открой Debug.cmd для подробной диагностики.");
    }
    pCloseHandle(process.process);
    pExitProcess(0);
}
