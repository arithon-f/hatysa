namespace MooServer;

/// Dónde está cada cosa en el disco (docs/installer.md; en la app, MooPaths.swift). Nadie más escribe rutas fijas.
internal static class MooPaths
{
    private static readonly string Home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);

    /// Raíz de datos: la app la pasa en MOO_DATA_DIR; sin ella, la de desarrollo.
    public static readonly string Data = Environment.GetEnvironmentVariable("MOO_DATA_DIR") is { Length: > 0 } d ? d : Home + "/Builds/MOO2016";

    /// Espejo que arma el instalador o, sin él, la instalación de GOG en Aplicaciones.
    private static readonly bool Mirror = Directory.Exists(Data + "/game/Data");
    public static readonly string GameRoot = Mirror ? Data + "/game" : "/Applications/Master of Orion.app/Contents/Resources/game";
    public static readonly string GameData = Mirror ? GameRoot + "/Data" : GameRoot + "/MasterOfOrion.app/Contents/Resources/Data";

    public static readonly string Extracted = Data + "/extracted";
    public static readonly string Support = Home + "/Library/Application Support/Hatysa";
    public static readonly string UserGame = Home + "/Master of Orion";
}
