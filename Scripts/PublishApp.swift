import Darwin

let paths = Array(CommandLine.arguments.dropFirst())
guard paths.count == 2 else { exit(EXIT_FAILURE) }
let (staged, destination) = (paths[0], paths[1])

if renamex_np(staged, destination, UInt32(RENAME_EXCL)) == 0 { exit(EXIT_SUCCESS) }
guard errno == EEXIST else {
    perror("Uygulama yerleştirilemedi")
    exit(EXIT_FAILURE)
}
if renamex_np(staged, destination, UInt32(RENAME_SWAP)) != 0 {
    perror("Uygulama değiştirilemedi")
    exit(EXIT_FAILURE)
}
