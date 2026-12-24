using System.Text.Json;
using Backend.Civilizations;
using Backend.Core;
using Backend.Fleets;
using Backend.Tactical;

namespace MooServer;

// Pantalla de diseño de naves (SWFShipBlueprintManagement, SWFResearchShipUpgrades).
// Usa exclusivamente las clases y acciones reales del motor: ShipBlueprint, WeaponSlot,
// ActionBlueprintEditor, ActionScrapBlueprint y ActionUpgradeBlueprint.

public sealed record ShipDesignFacingFactorsDto(
    float AnyCostMod,
    float AnySizeMod,
    float FrontRearCostMod,
    float FrontRearSizeMod,
    float SidesCostMod,
    float SidesSizeMod);

public sealed record ShipDesignOptionItemDto(int Index, string Key, string Name, string? Icon);

public sealed record ShipDesignHullDto(
    string Key,
    string Name,
    string FlagType,
    int HullClass,
    float Space,
    float Hp,
    int SpecialSlots,
    int WeaponSlots,
    float SupportCost,
    string Icon,
    int DefaultBlueprintId,
    List<ShipDesignOptionItemDto> Models);

public sealed record ShipDesignEquippedModuleDto(
    int SlotIndex,
    string Key,
    string Name,
    string Description,
    string Icon,
    string SlotKey,
    string SubType,
    string Category,
    float Size,
    float Cost,
    bool IsUnique,
    List<List<MpRunDto>> TacticalStats);

public sealed record ShipDesignEquippedWeaponDto(
    int SlotIndex,
    string ModuleKey,
    string Name,
    string Description,
    string Icon,
    string SubType,
    int Count,
    int Facing,
    string FacingLabel,
    bool HasFacing,
    List<string> EnabledMods,
    List<string> EnabledModNames,
    float Dps,
    float Range,
    float Cost,
    float Size,
    List<List<MpRunDto>> TacticalStats);

public sealed record ShipDesignUpgradePreviewDto(
    string UpgradedName,
    float ProductionCost,
    float MaintenanceCost,
    float TotalSpace,
    float UsedSpace,
    float AttackRating,
    float DefenseRating,
    float TotalHull,
    float ArmorResilience,
    float ShieldStrength,
    float ShieldAbsorption,
    float TravelSpeed,
    float CombatSpeed,
    float AverageWeaponDamage,
    float BeamAttack,
    float BeamDefense,
    float MissileDefense,
    float PointDefenseEffectiveness,
    float PayloadValue,
    float MaxWeaponRange,
    ShipDesignEquippedModuleDto? Engine,
    ShipDesignEquippedModuleDto? Armor,
    ShipDesignEquippedModuleDto? Computer,
    ShipDesignEquippedModuleDto? Shield,
    List<ShipDesignEquippedModuleDto> Specials,
    List<ShipDesignEquippedWeaponDto> Weapons);

public sealed record ShipDesignDto(
    int Id,
    string Name,
    string BaseName,
    string UpgradedName,
    int ProgressId,
    string HullKey,
    string HullName,
    string HullFlagType,
    int HullClass,
    string Icon,
    string Model,
    int ModelIdx,
    int DecalIdx,
    int Profile,
    string ProfileKey,
    string ProfileName,
    string ProfileIcon,
    bool UseTemplate,
    bool IsObsolete,
    bool IsNew,
    int FleetCount,
    float TotalScrapValue,
    bool CanScrap,
    int SpecialSlotsMax,
    int WeaponSlotsMax,
    float ProductionCost,
    float MaintenanceCost,
    float SupportCost,
    float TotalSpace,
    float UsedSpace,
    float AvailableSpace,
    float AttackRating,
    float DefenseRating,
    float TotalHull,
    float ArmorResilience,
    float ShieldStrength,
    float ShieldAbsorption,
    float TravelSpeed,
    float CombatSpeed,
    float AverageWeaponDamage,
    float BeamAttack,
    float BeamDefense,
    float MissileDefense,
    float PointDefenseEffectiveness,
    float PayloadValue,
    float MaxWeaponRange,
    ShipDesignEquippedModuleDto? Engine,
    ShipDesignEquippedModuleDto? Armor,
    ShipDesignEquippedModuleDto? Computer,
    ShipDesignEquippedModuleDto? Shield,
    List<ShipDesignEquippedModuleDto> Specials,
    List<ShipDesignEquippedWeaponDto> Weapons,
    bool HasUpgrade,
    ShipDesignUpgradePreviewDto? SuggestedUpgrade);

public sealed record ShipDesignsOverviewDto(
    List<ShipDesignDto> Blueprints,
    List<ShipDesignDto> ObsoleteBlueprints,
    int ActiveCount,
    int MaxDesigns,
    bool CanCreateNew,
    int UpgradeableCount,
    int UpgradeableTemplateCount,
    int UpgradeableCustomCount,
    List<ShipDesignHullDto> Hulls,
    ShipDesignFacingFactorsDto FacingFactors,
    List<ShipDesignOptionItemDto> Profiles,
    List<ShipDesignOptionItemDto> Decals,
    string RaceAssetFolder,
    List<ShipRefitDto> Refits,
    List<ShipRefitDto> AllRefits,
    float Credits,
    int ObsoleteTotal,
    ShipUpgradeTextsDto UpgradeTexts);

/// Las preguntas del original antes de mejorar diseños propios (SWFShipBlueprintManagement): uno, varios propios, o propios y del juego.
public sealed record ShipUpgradeTextsDto(string SingleTitle, string Single, string CustomTitle, string Custom, string BothTitle, string Both);

public sealed record ShipDesignModOptionDto(
    string Key,
    string Name,
    string ShortHand,
    string Description,
    float CostFactor,
    float SizeFactor,
    List<string> ExcludedMods,
    bool IsPointDefense);

public sealed record ShipDesignModuleOptionDto(
    string Key,
    string Name,
    string Description,
    string Icon,
    string SlotKey,
    string SubType,
    string Category,
    bool IsUnique,
    bool IsNew,
    float Size,
    float Cost,
    float Dps,
    float Range,
    bool HasFacing,
    float MinDamage,
    float MaxDamage,
    float Cooldown,
    List<List<MpRunDto>> TacticalStats,
    List<ShipDesignModOptionDto> AcceptedModifiers);

public sealed record ShipDesignOptionsDto(
    string HullKey,
    string HullName,
    float HullSpace,
    int SpecialSlotsMax,
    int WeaponSlotsMax,
    List<ShipDesignModuleOptionDto> Drives,
    List<ShipDesignModuleOptionDto> Armors,
    List<ShipDesignModuleOptionDto> Shields,
    List<ShipDesignModuleOptionDto> Computers,
    List<ShipDesignModuleOptionDto> Specials,
    List<ShipDesignModuleOptionDto> Weapons,
    ShipDesignDto DefaultDraft);

public sealed record ShipDesignPreviewDto(
    ShipDesignDto Design,
    bool CanSave,
    bool IsOverweight,
    bool MissingRequiredCore,
    string? ValidationMessage);

public sealed record ShipDesignSaveResultDto(
    int BlueprintId,
    string Message,
    ShipDesignsOverviewDto Overview);

public sealed record ShipDesignDeleteResultDto(
    int DeletedBlueprintId,
    string Message,
    ShipDesignsOverviewDto Overview);

public sealed record ShipDesignUpgradeResultDto(
    int UpgradedCount,
    int? BlueprintId,
    List<string> UpgradedNames,
    string Message,
    ShipDesignsOverviewDto Overview);

public sealed partial class GameSession
{
    private partial bool TryDispatchDisenos(string method, JsonElement? p, out object? result)
    {
        switch (method)
        {
            case "ship_designs":
                result = DisGetOverview(Program.GetBool(p, "includeObsolete", true));
                return true;
            case "ship_design_options":
                result = DisGetOptions(
                    Program.GetString(p, "hullKey") ?? Program.GetString(p, "hullId"),
                    Program.GetNullableInt(p, "blueprintId"));
                return true;
            case "ship_design_preview":
                result = DisPreview(p);
                return true;
            case "ship_design_auto":
                result = DisAutoDesign(
                    Program.GetString(p, "hullKey") ?? Program.GetString(p, "hullId"),
                    Program.GetNullableInt(p, "blueprintId"),
                    Program.GetString(p, "name"),
                    Program.GetString(p, "mode") ?? "edit");
                return true;
            case "ship_design_save":
                result = DisSave(p);
                return true;
            case "ship_design_rename":
                result = DisRename(
                    Program.GetRequiredInt(p, "blueprintId"),
                    Program.GetString(p, "name") ?? throw new ArgumentException("name required"));
                return true;
            case "ship_design_delete":
            case "ship_design_obsolete":
                result = DisDelete(Program.GetRequiredInt(p, "blueprintId"));
                return true;
            case "ship_design_upgrade":
                result = DisUpgradeSingle(Program.GetRequiredInt(p, "blueprintId"));
                return true;
            case "ship_refit":
                result = RefMejorar(Program.GetNullableInt(p, "blueprintId"), FlIntList(p, "shipIds"), Program.GetBool(p, "revealAll", false));
                return true;
            case "ship_design_update_all":
                result = DisUpgradeAll(Program.GetString(p, "scope") ?? "all");
                return true;
            default:
                result = null;
                return false;
        }
    }

    // --- Lectura general de diseños (SWFShipBlueprintManagement.LoadBlueprintsData) ---

    private ShipDesignsOverviewDto DisGetOverview(bool includeObsolete)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        string folder = ResolveRaceAssetFolder(civ.race);
        string shipFolder = ResolveShipAssetFolder(civ.race);

        var allAllowed = civ.knownBlueprints.FindAll(b => b.hull != null && b.hull.allowedShipDesign);
        var activeBps = allAllowed
            .Where(b => !b.IsObsolete())
            .OrderBy(b => b.hull.hullClass)
            .ThenBy(b => b.GetOriginalBlueprintID())
            .ToList();

        int distinctHulls = allAllowed
            .GroupBy(b => b.hull.key)
            .Count();
        int maxDesigns = distinctHulls + ShipBlueprint.ADDITIONAL_DESIGNS;
        int activeCount = activeBps.Count;

        int upgTotal = 0;
        int upgTemplate = 0;
        int upgCustom = 0;
        var activeDtos = new List<ShipDesignDto>(activeBps.Count);
        foreach (var bp in activeBps)
        {
            var suggested = DisResolveSuggestedUpgrade(bp, civ);
            if (suggested != null)
            {
                upgTotal++;
                if (bp.useTemplate) upgTemplate++;
                else upgCustom++;
            }
            activeDtos.Add(DisToDto(bp, civ, u, shipFolder, activeCount, suggested));
        }

        var obsoleteDtos = new List<ShipDesignDto>();
        if (includeObsolete)
        {
            // Los que siguen en servicio van siempre, aunque sean antiguos; del resto, los 30 más recientes
            var enServicio = civ.fleets.SelectMany(f => f.Ships).Where(s => !s.IsDeleted()).Select(s => s.blueprint).ToHashSet();
            var obsBps = allAllowed
                .Where(b => b.IsObsolete())
                .OrderByDescending(enServicio.Contains)
                .ThenByDescending(b => b.ID)
                .Take(Math.Max(30, allAllowed.Count(b => b.IsObsolete() && enServicio.Contains(b))))
                .ToList();
            foreach (var bp in obsBps)
            {
                obsoleteDtos.Add(DisToDto(bp, civ, u, shipFolder, activeCount, suggested: null));
            }
        }

        var hulls = DisGetAvailableHulls(civ, shipFolder);
        var facingFactors = new ShipDesignFacingFactorsDto(
            WeaponSlot.FACING_ANY_COST_MOD,
            WeaponSlot.FACING_ANY_SIZE_MOD,
            WeaponSlot.FACING_FRONTREAR_COST_MOD,
            WeaponSlot.FACING_FRONTREAR_SIZE_MOD,
            WeaponSlot.FACING_SIDES_COST_MOD,
            WeaponSlot.FACING_SIDES_SIZE_MOD);

        var profiles = new List<ShipDesignOptionItemDto>
        {
            DisProfileOption(TacticalSquadron.Profile.none),
            DisProfileOption(TacticalSquadron.Profile.sniper),
            DisProfileOption(TacticalSquadron.Profile.blitzer),
            DisProfileOption(TacticalSquadron.Profile.brawler),
        };

        var decals = new List<ShipDesignOptionItemDto>
        {
            new(0, "none", DisLoc("FE_NONE", "None"), null),
            new(1, "decal_1", DisLoc("FE_DECAL_1", "Decal 1"), null),
            new(2, "decal_2", DisLoc("FE_DECAL_2", "Decal 2"), null),
            new(3, "decal_3", DisLoc("FE_DECAL_3", "Decal 3"), null),
        };

        return new ShipDesignsOverviewDto(
            Blueprints: activeDtos,
            ObsoleteBlueprints: obsoleteDtos,
            ActiveCount: activeCount,
            MaxDesigns: maxDesigns,
            CanCreateNew: activeCount < maxDesigns && hulls.Count > 0,
            UpgradeableCount: upgTotal,
            UpgradeableTemplateCount: upgTemplate,
            UpgradeableCustomCount: upgCustom,
            Hulls: hulls,
            FacingFactors: facingFactors,
            Profiles: profiles,
            Decals: decals,
            RaceAssetFolder: folder,
            Refits: RefLista(civ, todos: false),
            AllRefits: RefLista(civ, todos: true),
            Credits: civ.billionCredits,
            ObsoleteTotal: allAllowed.Count - activeCount,
            UpgradeTexts: DisPreguntasMejora());
    }

    private static ShipUpgradeTextsDto DisPreguntasMejora()
    {
        static string T(string key, string fallback) => DisLoc("FE_USER_SHIP_UPGRADE_" + key, fallback).Replace("<br>", "\n");
        return new(T("TITLE", "Upgrade Custom Blueprint?"), T("DESCRIPTION", "This is your own design. Shall we continue with the Auto-Upgrade?"),
            T("CUSTOM_TITLE", "Upgrade Custom Blueprints"), T("CUSTOM_DESCRIPTION", "These are your own designs. Shall we continue with the Auto-Upgrade?"),
            T("BOTH_TITLE", "Upgrade Multiple Blueprints"), T("BOTH_DESCRIPTION", "Some of these are your own designs. Shall we continue with the Auto-Upgrade?"));
    }

    private List<ShipDesignHullDto> DisGetAvailableHulls(MajorCivilization civ, string folder)
    {
        var list = new List<ShipDesignHullDto>();
        foreach (var h in civ.knownShipHulls.Where(h => h != null && h.allowedShipDesign).OrderBy(h => h.hullClass))
        {
            var baseBp = DisFindBaseBlueprintForHull(civ, h.key);
            if (baseBp == null) continue;

            var models = new List<ShipDesignOptionItemDto>();
            try
            {
                var hm = SerializedData<ShipHullModel>.Get("hullmodel_" + h.flagType);
                if (hm?.models != null)
                {
                    for (int i = 0; i < hm.models.Count; i++)
                    {
                        string modelName = ShipHullModel.GetModelName(h.key, i);
                        string locKey = "FE_" + modelName;
                        string label = DisLoc(locKey, $"Model {i + 1}");
                        models.Add(new ShipDesignOptionItemDto(i, modelName, label, null));
                    }
                }
            }
            catch { }
            if (models.Count == 0)
            {
                models.Add(new ShipDesignOptionItemDto(0, baseBp.model ?? "", "Model 1", null));
            }

            string icon = "";
            try { icon = baseBp.GetIcon(folder, "holographic") ?? ""; } catch { }

            list.Add(new ShipDesignHullDto(
                Key: h.key,
                Name: DisLoc(h.GetName(), h.key),
                FlagType: h.flagType ?? "",
                HullClass: h.hullClass,
                Space: baseBp.GetHullTotalSpace(civ),
                Hp: h.hp,
                SpecialSlots: h.specialSlots,
                WeaponSlots: h.weaponSlots,
                SupportCost: baseBp.GetSupportCost(),
                Icon: icon,
                DefaultBlueprintId: baseBp.ID,
                Models: models));
        }
        return list;
    }

    /// Determina si ActionUpgradeBlueprint realmente mejorará el diseño (mismo criterio que Civilization.cs), sin mutar el diseño real.
    private ShipBlueprint? DisResolveSuggestedUpgrade(ShipBlueprint bp, MajorCivilization civ)
    {
        if (bp.IsObsolete()) return null;
        try
        {
            var probe = bp.Clone(includeUniverse: true);
            probe.Upgrade(civ, isPreview: true, registerInUniverse: false);
            return (probe.isUpgraded && probe.isPreview) ? probe.sugestedUpgrade : null;
        }
        catch
        {
            return null;
        }
    }

    /// Diseño activo que el editor muestra (ship_designs solo lista cascos con allowedShipDesign).
    private static ShipBlueprint DisRequireEditable(MajorCivilization civ, int blueprintId) =>
        civ.knownBlueprints.FirstOrDefault(b => b.ID == blueprintId && !b.IsObsolete() && b.hull != null && b.hull.allowedShipDesign)
            ?? throw new InvalidOperationException("Active blueprint not found.");

    private ShipBlueprint? DisFindBaseBlueprintForHull(MajorCivilization civ, string hullKey)
    {
        var u = RequireUniverse();
        var def = civ.shipBuilder?.defaultBlueprints?
            .FirstOrDefault(b => b != null && b.hull != null && b.hull.key == hullKey && u.GetObject(b.ID) is ShipBlueprint);
        if (def != null) return def;

        return civ.knownBlueprints
            .FirstOrDefault(b => b != null && b.hull != null && b.hull.key == hullKey && !b.IsObsolete() && u.GetObject(b.ID) is ShipBlueprint)
            ?? civ.knownBlueprints
            .FirstOrDefault(b => b != null && b.hull != null && b.hull.key == hullKey && u.GetObject(b.ID) is ShipBlueprint);
    }

    // --- Opciones de módulos disponibles para un casco o diseño ---

    private ShipDesignOptionsDto DisGetOptions(string? hullKey, int? blueprintId)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        string folder = ResolveShipAssetFolder(civ.race);

        ShipBlueprint? sourceBp = null;
        if (blueprintId.HasValue)
        {
            sourceBp = civ.knownBlueprints.FirstOrDefault(b => b.ID == blueprintId.Value)
                    ?? u.GetObject(blueprintId.Value) as ShipBlueprint;
            if (sourceBp == null) throw new InvalidOperationException($"Blueprint {blueprintId} not found.");
            hullKey = sourceBp.hull.key;
        }

        if (string.IsNullOrWhiteSpace(hullKey))
        {
            var firstHull = civ.knownShipHulls.Where(h => h != null && h.allowedShipDesign).OrderBy(h => h.hullClass).FirstOrDefault()
                ?? throw new InvalidOperationException("No editable ship hulls are available.");
            hullKey = firstHull.key;
        }

        var hull = civ.knownShipHulls.FirstOrDefault(h => h.key == hullKey)
            ?? SerializedData<ShipHullType>.Get(hullKey)
            ?? throw new InvalidOperationException($"Unknown ship hull '{hullKey}'.");

        var baseBp = sourceBp ?? DisFindBaseBlueprintForHull(civ, hull.key)
            ?? throw new InvalidOperationException($"No base blueprint found for hull '{hull.key}'.");

        var draft = baseBp.Clone(includeUniverse: true);
        draft.OnBlueprintUpgraded();

        var modules = civ.knownShipModules
            .Where(m => m != null && !m.isOnlyCivilian && m.slot != null)
            .Distinct()
            .ToList();

        modules.Sort((m1, m2) =>
        {
            float c1 = m1.GetResearchCost(civ);
            float c2 = m2.GetResearchCost(civ);
            if (c1 < c2) return 1;
            if (c1 > c2) return -1;
            return string.Compare(m1.key, m2.key, StringComparison.Ordinal);
        });

        var drives = new List<ShipDesignModuleOptionDto>();
        var armors = new List<ShipDesignModuleOptionDto>();
        var shields = new List<ShipDesignModuleOptionDto>();
        var computers = new List<ShipDesignModuleOptionDto>();
        var specials = new List<ShipDesignModuleOptionDto>();
        var weapons = new List<ShipDesignModuleOptionDto>();

        foreach (var m in modules)
        {
            var dto = DisModuleOptionToDto(m, hull, civ);
            switch (m.slot.key)
            {
                case "shipslot_drive": drives.Add(dto); break;
                case "shipslot_armor": armors.Add(dto); break;
                case "shipslot_shield": shields.Add(dto); break;
                case "shipslot_computer": computers.Add(dto); break;
                case "shipslot_special": specials.Add(dto); break;
                case "shipslot_weapon": weapons.Add(dto); break;
            }
        }

        int activeCount = civ.knownBlueprints.Count(b => b.hull != null && b.hull.allowedShipDesign && !b.IsObsolete());
        return new ShipDesignOptionsDto(
            HullKey: hull.key,
            HullName: DisLoc(hull.GetName(), hull.key),
            HullSpace: draft.GetHullTotalSpace(civ),
            SpecialSlotsMax: hull.specialSlots,
            WeaponSlotsMax: hull.weaponSlots,
            Drives: drives,
            Armors: armors,
            Shields: shields,
            Computers: computers,
            Specials: specials,
            Weapons: weapons,
            DefaultDraft: DisToDto(draft, civ, u, folder, activeCount, suggested: null));
    }

    private ShipDesignModuleOptionDto DisModuleOptionToDto(ShipModule m, ShipHullType hull, MajorCivilization civ)
    {
        float size = m.GetSize(hull) * civ.GetMiniaturizationSpaceModifier(m);
        float cost = (float)Math.Floor(m.GetCost(hull) * civ.GetMiniaturizationCostModifier(m));
        float dps = 0f;
        float range = 0f;
        bool hasFacing = false;
        float minDmg = 0f;
        float maxDmg = 0f;
        float cooldown = 0f;
        var mods = new List<ShipDesignModOptionDto>();

        if (m.slot.key == "shipslot_weapon" && m.weaponType != null)
        {
            var ws = new WeaponSlot
            {
                count = 1,
                facing = m.weaponType.hasFacing ? TacticalShip.Side.Front : TacticalShip.Side.Any,
                module = m,
                enabledMods = new List<ShipModuleModType>()
            };
            ws.CalculateFactors();
            dps = DisCazas(m)?.Dps ?? ws.DPS;
            range = ws.Range;
            hasFacing = m.weaponType.hasFacing;
            minDmg = ws.DamageMin;
            maxDmg = ws.DamageMax;
            cooldown = ws.Cooldown;

            bool allModsUnlocked = civ.knownModulesWithModifiersEnabled.Contains(m);
            if (m.weaponType.acceptedModifiers != null)
            {
                foreach (var modKey in m.weaponType.acceptedModifiers)
                {
                    if (!allModsUnlocked && modKey != ShipModuleModType.POINT_DEFENSE) continue;
                    try
                    {
                        var mod = SerializedData<ShipModuleModType>.Get(modKey);
                        if (mod == null) continue;
                        mods.Add(new ShipDesignModOptionDto(
                            Key: mod.key,
                            Name: DisLoc(mod.GetName(), mod.key),
                            ShortHand: DisLoc(mod.GetShortHand(), mod.key),
                            Description: DisLoc(mod.GetDescription(), ""),
                            CostFactor: mod.costFactor,
                            SizeFactor: mod.sizeFactor,
                            ExcludedMods: mod.excludedMods?.ToList() ?? new List<string>(),
                            IsPointDefense: mod.isPointDefense));
                    }
                    catch { }
                }
            }
        }
        else if (m.weaponType != null)
        {
            range = m.weaponType.weaponRange;
        }

        var stats = DisReadModuleStats(m, null);
        return new ShipDesignModuleOptionDto(
            Key: m.key,
            Name: DisLoc(m.GetName(), m.key),
            Description: DisLoc(m.GetDescription(), ""),
            Icon: m.GetIcon() ?? m.icon ?? "",
            SlotKey: m.slot.key,
            SubType: m.subType ?? "",
            Category: m.category ?? "",
            IsUnique: m.isUnique,
            IsNew: m.isNew,
            Size: size,
            Cost: cost,
            Dps: dps,
            Range: range,
            HasFacing: hasFacing,
            MinDamage: minDmg,
            MaxDamage: maxDmg,
            Cooldown: cooldown,
            TacticalStats: stats,
            AcceptedModifiers: mods);
    }

    // --- Vista previa en vivo sin guardar ---

    private ShipDesignPreviewDto DisPreview(JsonElement? p)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        string folder = ResolveShipAssetFolder(civ.race);

        var built = DisBuildDraftFromParams(p, civ, u);
        var validation = DisValidateDraft(built.Draft, built.Original, built.IsEdit, built.RequestedName, built.SlotError, civ);
        int activeCount = civ.knownBlueprints.Count(b => b.hull != null && b.hull.allowedShipDesign && !b.IsObsolete());

        return new ShipDesignPreviewDto(
            Design: DisToDto(built.Draft, civ, u, folder, activeCount, suggested: null),
            CanSave: validation.CanSave,
            IsOverweight: validation.IsOverweight,
            MissingRequiredCore: validation.MissingRequiredCore,
            ValidationMessage: validation.Message);
    }

    // --- Auto-diseño usando el motor (ShipBlueprint.AssignUpgrades sobre un clon) ---

    private ShipDesignPreviewDto DisAutoDesign(string? hullKey, int? blueprintId, string? requestedName, string mode)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();
        string folder = ResolveShipAssetFolder(civ.race);

        bool isEdit = string.Equals(mode, "edit", StringComparison.OrdinalIgnoreCase) && blueprintId.HasValue;
        ShipBlueprint? original = null;
        ShipBlueprint baseBp;

        if (isEdit && blueprintId.HasValue)
        {
            original = civ.knownBlueprints.FirstOrDefault(b => b.ID == blueprintId.Value)
                ?? throw new InvalidOperationException($"Blueprint {blueprintId} not found.");
            // Para auto-diseño desde una nave editada, partimos de la plantilla de su casco para obtener el equipamiento óptimo actual
            baseBp = DisFindBaseBlueprintForHull(civ, original.hull.key) ?? original;
        }
        else
        {
            if (string.IsNullOrWhiteSpace(hullKey))
            {
                if (blueprintId.HasValue && u.GetObject(blueprintId.Value) is ShipBlueprint refBp)
                    hullKey = refBp.hull.key;
                else
                    hullKey = civ.knownShipHulls.Where(h => h != null && h.allowedShipDesign).OrderBy(h => h.hullClass).FirstOrDefault()?.key
                        ?? throw new InvalidOperationException("No editable ship hulls are available.");
            }
            baseBp = DisFindBaseBlueprintForHull(civ, hullKey)
                ?? throw new InvalidOperationException($"No base blueprint for hull '{hullKey}'.");
        }

        var draft = baseBp.Clone(includeUniverse: true);
        draft.useTemplate = true;
        draft.AssignUpgrades();
        draft.OnBlueprintUpgraded();

        if (original != null)
        {
            draft.id = original.ID;
            draft.name = !string.IsNullOrWhiteSpace(requestedName) ? requestedName.Trim() : original.GetName(withoutVersion: true);
            draft.modelIdx = original.modelIdx;
            draft.decalIdx = original.decalIdx;
            draft.model = original.model;
            draft.profile = original.profile;
        }
        else if (!string.IsNullOrWhiteSpace(requestedName))
        {
            draft.name = requestedName.Trim();
        }

        var validation = DisValidateDraft(draft, original, isEdit, draft.GetName(withoutVersion: true), null, civ);
        int activeCount = civ.knownBlueprints.Count(b => b.hull != null && b.hull.allowedShipDesign && !b.IsObsolete());

        return new ShipDesignPreviewDto(
            Design: DisToDto(draft, civ, u, folder, activeCount, suggested: null),
            CanSave: validation.CanSave,
            IsOverweight: validation.IsOverweight,
            MissingRequiredCore: validation.MissingRequiredCore,
            ValidationMessage: validation.Message);
    }

    // --- Guardar diseño (ActionBlueprintEditor: Build o Upgrade) ---

    private ShipDesignSaveResultDto DisSave(JsonElement? p)
    {
        var u = RequireUniverse();
        var civ = RequireLocalCiv();

        var built = DisBuildDraftFromParams(p, civ, u);
        var validation = DisValidateDraft(built.Draft, built.Original, built.IsEdit, built.RequestedName, built.SlotError, civ);
        if (!validation.CanSave)
            throw new InvalidOperationException(validation.Message ?? "This ship design cannot be saved.");

        if (!built.IsEdit)
        {
            var allAllowed = civ.knownBlueprints.FindAll(b => b.hull != null && b.hull.allowedShipDesign);
            int activeCount = allAllowed.Count(b => !b.IsObsolete());
            int distinctHulls = allAllowed.GroupBy(b => b.hull.key).Count();
            int maxDesigns = distinctHulls + ShipBlueprint.ADDITIONAL_DESIGNS;
            if (activeCount >= maxDesigns)
                throw new InvalidOperationException(DisLoc("FE_NO_SLOT_AVAILABLE", "No blueprint slots available."));
        }

        built.Draft.name = built.RequestedName;
        var data = built.Draft.GetData();
        // ActionBlueprintEditor(Build) clona universe.GetObject(data.id), que debe ser un ShipBlueprint registrado
        data.id = built.IsEdit ? built.Original!.ID : built.BaseBlueprint.ID;

        var existingIds = civ.knownBlueprints.Select(b => b.ID).ToHashSet();
        var editorAction = built.IsEdit ? ActionBlueprintEditor.EditorAction.Upgrade : ActionBlueprintEditor.EditorAction.Build;
        FlRun(new ActionBlueprintEditor(civ, data, editorAction));

        int newId = built.IsEdit
            ? (built.Original!.blueprintUpgradedBy?.ID ?? civ.knownBlueprints.LastOrDefault(b => !existingIds.Contains(b.ID))?.ID ?? built.Original.ID)
            : (civ.knownBlueprints.LastOrDefault(b => !existingIds.Contains(b.ID))?.ID ?? -1);

        if (newId <= 0)
            throw new InvalidOperationException("The engine did not register the new ship blueprint.");

        var saved = civ.knownBlueprints.FirstOrDefault(b => b.ID == newId);
        string msg = built.IsEdit
            ? $"{DisLoc(saved?.GetName() ?? built.RequestedName, built.RequestedName).ToUpperInvariant()} saved."
            : $"{DisLoc(saved?.GetName() ?? built.RequestedName, built.RequestedName).ToUpperInvariant()} created.";

        return new ShipDesignSaveResultDto(newId, msg, DisGetOverview(includeObsolete: true));
    }

    // --- Renombrar (usa ActionBlueprintEditor.Upgrade como en Civilization.cs) ---

    private ShipDesignSaveResultDto DisRename(int blueprintId, string rawName)
    {
        var civ = RequireLocalCiv();
        string name = rawName.Trim();
        if (string.IsNullOrWhiteSpace(name))
            throw new ArgumentException("Design name cannot be empty.");

        var bp = DisRequireEditable(civ, blueprintId);

        if (bp.GetName(withoutVersion: true) == name)
            return new ShipDesignSaveResultDto(bp.ID, "Name unchanged.", DisGetOverview(includeObsolete: true));

        if (!civ.IsBlueprintNameAvailable(name))
            throw new InvalidOperationException($"The name '{name}' is already in use.");

        var data = bp.GetData();
        data.id = bp.ID;
        data.name = name;
        FlRun(new ActionBlueprintEditor(civ, data, ActionBlueprintEditor.EditorAction.Upgrade));

        int newId = bp.blueprintUpgradedBy?.ID ?? bp.ID;
        return new ShipDesignSaveResultDto(newId, $"Renamed to {name.ToUpperInvariant()}.", DisGetOverview(includeObsolete: true));
    }

    // --- Marcar como obsoleto / borrar (ActionScrapBlueprint) ---

    private ShipDesignDeleteResultDto DisDelete(int blueprintId)
    {
        var civ = RequireLocalCiv();
        var bp = civ.knownBlueprints.FirstOrDefault(b => b.ID == blueprintId && b.hull != null && b.hull.allowedShipDesign)
            ?? throw new InvalidOperationException("Blueprint not found.");
        if (bp.IsObsolete())
            throw new InvalidOperationException("This blueprint is already obsolete.");

        int activeCount = civ.knownBlueprints.Count(b => b.hull != null && b.hull.allowedShipDesign && !b.IsObsolete());
        if (activeCount <= 1)
            throw new InvalidOperationException(DisLoc("FE_SHIP_LAST_SCRAP_DESCRIPTION", "You cannot scrap your last active ship design."));

        string oldName = DisLoc(bp.GetName(), bp.name);
        FlRun(new ActionScrapBlueprint(civ, bp.ID));

        return new ShipDesignDeleteResultDto(
            DeletedBlueprintId: blueprintId,
            Message: $"{oldName.ToUpperInvariant()} is now obsolete.",
            Overview: DisGetOverview(includeObsolete: true));
    }

    // --- Actualizar diseños al último equipo (ActionUpgradeBlueprint) ---

    private ShipDesignUpgradeResultDto DisUpgradeSingle(int blueprintId)
    {
        var civ = RequireLocalCiv();
        var bp = DisRequireEditable(civ, blueprintId);

        string oldName = DisLoc(bp.GetName(), bp.name);
        FlRun(new ActionUpgradeBlueprint(civ, bp));

        var upgraded = bp.blueprintUpgradedBy;
        if (upgraded == null)
        {
            return new ShipDesignUpgradeResultDto(
                UpgradedCount: 0,
                BlueprintId: bp.ID,
                UpgradedNames: new List<string>(),
                Message: $"{oldName.ToUpperInvariant()} is already up to date.",
                Overview: DisGetOverview(includeObsolete: true));
        }

        string newName = DisLoc(upgraded.GetName(), upgraded.name);
        return new ShipDesignUpgradeResultDto(
            UpgradedCount: 1,
            BlueprintId: upgraded.ID,
            UpgradedNames: new List<string> { $"{oldName} → {newName}" },
            Message: $"{oldName.ToUpperInvariant()} upgraded to {newName.ToUpperInvariant()}.",
            Overview: DisGetOverview(includeObsolete: true));
    }

    private ShipDesignUpgradeResultDto DisUpgradeAll(string scope)
    {
        var civ = RequireLocalCiv();
        string normScope = (scope ?? "all").Trim().ToLowerInvariant();
        var candidates = civ.knownBlueprints
            .Where(b => b.hull != null && b.hull.allowedShipDesign && !b.IsObsolete())
            .Where(b => normScope switch
            {
                "template" => b.useTemplate,
                "custom" => !b.useTemplate,
                _ => true
            })
            .ToList();

        var upgradedNames = new List<string>();
        if (normScope == "all")
        {
            var before = candidates.Select(b => (Bp: b, Name: DisLoc(b.GetName(), b.name))).ToList();
            FlRun(new ActionUpgradeBlueprint(civ, null));
            foreach (var entry in before)
            {
                if (entry.Bp.blueprintUpgradedBy != null)
                    upgradedNames.Add($"{entry.Name} → {DisLoc(entry.Bp.blueprintUpgradedBy.GetName(), entry.Bp.blueprintUpgradedBy.name)}");
            }
        }
        else
        {
            foreach (var bp in candidates)
            {
                if (DisResolveSuggestedUpgrade(bp, civ) == null) continue;
                string oldName = DisLoc(bp.GetName(), bp.name);
                FlRun(new ActionUpgradeBlueprint(civ, bp));
                if (bp.blueprintUpgradedBy != null)
                    upgradedNames.Add($"{oldName} → {DisLoc(bp.blueprintUpgradedBy.GetName(), bp.blueprintUpgradedBy.name)}");
            }
        }

        string msg = upgradedNames.Count > 0
            ? $"{upgradedNames.Count} design{(upgradedNames.Count == 1 ? "" : "s")} upgraded."
            : "All designs are already up to date.";

        return new ShipDesignUpgradeResultDto(
            UpgradedCount: upgradedNames.Count,
            BlueprintId: null,
            UpgradedNames: upgradedNames,
            Message: msg,
            Overview: DisGetOverview(includeObsolete: true));
    }

    // --- Construcción y validación de borradores ---

    private sealed record BuiltDraft(
        ShipBlueprint Draft,
        ShipBlueprint BaseBlueprint,
        ShipBlueprint? Original,
        bool IsEdit,
        string RequestedName,
        string? SlotError);

    private BuiltDraft DisBuildDraftFromParams(JsonElement? p, MajorCivilization civ, Universe u)
    {
        string mode = (Program.GetString(p, "mode") ?? "create").Trim().ToLowerInvariant();
        int? bpId = Program.GetNullableInt(p, "blueprintId");
        string? hullKey = Program.GetString(p, "hullKey") ?? Program.GetString(p, "hullId");

        bool isEdit = mode == "edit" && bpId.HasValue;
        ShipBlueprint? original = null;
        ShipBlueprint baseBp;

        if (isEdit)
        {
            original = DisRequireEditable(civ, bpId!.Value);
            baseBp = original;
            hullKey = original.hull.key;
        }
        else
        {
            if (string.IsNullOrWhiteSpace(hullKey))
            {
                if (bpId.HasValue && u.GetObject(bpId.Value) is ShipBlueprint refBp)
                    hullKey = refBp.hull.key;
                else
                    throw new ArgumentException("hullKey or blueprintId is required.");
            }
            baseBp = DisFindBaseBlueprintForHull(civ, hullKey)
                ?? throw new InvalidOperationException($"No base blueprint available for hull '{hullKey}'.");
            if (!baseBp.hull.allowedShipDesign)   // el editor no ofrece estos cascos (transportes de tropas, etc.)
                throw new InvalidOperationException($"Hull '{hullKey}' cannot be designed.");
        }

        var draft = baseBp.Clone(includeUniverse: true);
        string requestedName = (Program.GetString(p, "name") ?? draft.GetName(withoutVersion: true)).Trim();
        draft.name = requestedName;

        int modelIdx = Program.GetInt(p, "modelIdx", draft.modelIdx);
        int modelCount = ShipHullModel.GetModelCount(draft.hull.key);
        if (modelCount > 0) modelIdx = Math.Clamp(modelIdx, 0, modelCount - 1);
        draft.modelIdx = modelIdx;
        string modelName = ShipHullModel.GetModelName(draft.hull.key, modelIdx);
        if (!string.IsNullOrEmpty(modelName)) draft.model = modelName;

        draft.decalIdx = Math.Clamp(Program.GetInt(p, "decalIdx", draft.decalIdx), 0, 3);
        int profileInt = Program.GetInt(p, "profile", (int)draft.profile);
        if (Enum.IsDefined(typeof(TacticalSquadron.Profile), profileInt))
            draft.profile = (TacticalSquadron.Profile)profileInt;

        string? slotError = null;

        // Sistemas centrales: si el parámetro viene explícito, reemplazar (null/"" limpia el slot)
        if (DisHasProperty(p, "engineKey"))
            draft.engine = DisResolveKnownModule(civ, Program.GetString(p, "engineKey"), "shipslot_drive", ref slotError);
        if (DisHasProperty(p, "armorKey"))
            draft.armor = DisResolveKnownModule(civ, Program.GetString(p, "armorKey"), "shipslot_armor", ref slotError);
        if (DisHasProperty(p, "computerKey"))
            draft.computer = DisResolveKnownModule(civ, Program.GetString(p, "computerKey"), "shipslot_computer", ref slotError);
        if (DisHasProperty(p, "shieldKey"))
            draft.shield = DisResolveKnownModule(civ, Program.GetString(p, "shieldKey"), "shipslot_shield", ref slotError);

        // Especiales
        if (DisHasProperty(p, "specialKeys"))
        {
            draft.specials.Clear();
            var seenKeys = new HashSet<string>();
            var seenCategories = new HashSet<string>();
            if (p!.Value.TryGetProperty("specialKeys", out var spArr) && spArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var el in spArr.EnumerateArray())
                {
                    if (el.ValueKind != JsonValueKind.String) continue;
                    string? key = el.GetString();
                    if (string.IsNullOrWhiteSpace(key)) continue;
                    var mod = DisResolveKnownModule(civ, key, "shipslot_special", ref slotError);
                    if (mod == null) continue;
                    if (!seenKeys.Add(mod.key))
                    {
                        slotError ??= $"Duplicate special system '{DisLoc(mod.GetName(), mod.key)}'.";
                        continue;
                    }
                    if (!string.IsNullOrEmpty(mod.category) && !seenCategories.Add(mod.category))
                    {
                        slotError ??= $"Special system category conflict for '{DisLoc(mod.GetName(), mod.key)}'.";
                        continue;
                    }
                    draft.specials.Add(mod);
                }
            }
            if (draft.specials.Count > draft.hull.specialSlots)
                slotError ??= $"Too many special systems ({draft.specials.Count}/{draft.hull.specialSlots}).";
        }

        // Armas
        if (DisHasProperty(p, "weapons"))
        {
            draft.weapons.Clear();
            if (p!.Value.TryGetProperty("weapons", out var wArr) && wArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var el in wArr.EnumerateArray())
                {
                    if (el.ValueKind != JsonValueKind.Object) continue;
                    string? key = Program.GetString(el, "moduleKey") ?? Program.GetString(el, "key");
                    int count = Program.GetInt(el, "count", 1);
                    if (string.IsNullOrWhiteSpace(key) || count <= 0) continue;
                    var mod = DisResolveKnownModule(civ, key, "shipslot_weapon", ref slotError);
                    if (mod == null || mod.weaponType == null) continue;

                    int facingInt = Program.GetInt(el, "facing", mod.weaponType.hasFacing ? (int)TacticalShip.Side.Front : (int)TacticalShip.Side.Any);
                    var facing = DisParseFacing(facingInt, mod.weaponType.hasFacing);

                    var enabledMods = new List<ShipModuleModType>();
                    bool allModsUnlocked = civ.knownModulesWithModifiersEnabled.Contains(mod);
                    if (el.TryGetProperty("enabledMods", out var modsEl) && modsEl.ValueKind == JsonValueKind.Array)
                    {
                        foreach (var mEl in modsEl.EnumerateArray())
                        {
                            if (mEl.ValueKind != JsonValueKind.String) continue;
                            string? mk = mEl.GetString();
                            if (string.IsNullOrWhiteSpace(mk)) continue;
                            if (mod.weaponType.acceptedModifiers == null || !mod.weaponType.acceptedModifiers.Contains(mk)) continue;
                            if (!allModsUnlocked && mk != ShipModuleModType.POINT_DEFENSE) continue;
                            try
                            {
                                var modType = SerializedData<ShipModuleModType>.Get(mk);
                                if (modType == null) continue;
                                // Respetar exclusiones mutuas
                                bool excluded = enabledMods.Any(em =>
                                    (em.excludedMods != null && em.excludedMods.Contains(modType.key)) ||
                                    (modType.excludedMods != null && modType.excludedMods.Contains(em.key)));
                                if (excluded) continue;
                                if (modType.isPointDefense) facing = TacticalShip.Side.Any;
                                enabledMods.Add(modType);
                            }
                            catch { }
                        }
                    }

                    var ws = new WeaponSlot
                    {
                        module = mod,
                        count = Math.Clamp(count, 1, 99),
                        facing = facing,
                        enabledMods = enabledMods
                    };
                    ws.CalculateFactors();
                    draft.weapons.Add(ws);
                }
            }
            if (draft.weapons.Count > draft.hull.weaponSlots)
                slotError ??= $"Too many weapon banks ({draft.weapons.Count}/{draft.hull.weaponSlots}).";
        }

        draft.OnBlueprintUpgraded();
        return new BuiltDraft(draft, baseBp, original, isEdit, requestedName, slotError);
    }

    private (bool CanSave, bool IsOverweight, bool MissingRequiredCore, string? Message) DisValidateDraft(
        ShipBlueprint draft,
        ShipBlueprint? original,
        bool isEdit,
        string requestedName,
        string? slotError,
        MajorCivilization civ)
    {
        bool overweight = draft.GetAvailableSpace() < -0.001f;
        bool missingCore = draft.armor == null || draft.engine == null;

        if (!string.IsNullOrEmpty(slotError))
            return (false, overweight, missingCore, slotError);
        if (overweight)
            return (false, true, missingCore, DisLoc("FE_SHIP_OVERWEIGHT_TITLE", "Design exceeds available hull space."));
        if (missingCore)
            return (false, false, true, DisLoc("FE_SHIP_CORESYSTEM_TITLE", "Drive and Armor are required core systems."));
        if (string.IsNullOrWhiteSpace(requestedName))
            return (false, false, false, "Enter a name for this ship design.");

        bool sameBaseName = isEdit && original != null && original.GetName(withoutVersion: true) == requestedName;
        if (!sameBaseName && !civ.IsBlueprintNameAvailable(requestedName))
            return (false, false, false, $"The name '{requestedName}' is already used by another design.");

        return (true, false, false, null);
    }

    private static ShipModule? DisResolveKnownModule(MajorCivilization civ, string? key, string expectedSlot, ref string? slotError)
    {
        if (string.IsNullOrWhiteSpace(key)) return null;
        var mod = civ.knownShipModules.FirstOrDefault(m => m != null && !m.isOnlyCivilian && m.key == key);
        if (mod == null)
        {
            slotError ??= $"Module '{key}' is not researched.";
            return null;
        }
        if (mod.slot == null || mod.slot.key != expectedSlot)
        {
            slotError ??= $"Module '{key}' does not fit in {expectedSlot}.";
            return null;
        }
        return mod;
    }

    private static bool DisHasProperty(JsonElement? p, string name) =>
        p.HasValue && p.Value.ValueKind == JsonValueKind.Object && p.Value.TryGetProperty(name, out _);

    private static TacticalShip.Side DisParseFacing(int raw, bool hasFacing)
    {
        if (!hasFacing) return TacticalShip.Side.Any;
        return raw switch
        {
            (int)TacticalShip.Side.Front => TacticalShip.Side.Front,
            (int)TacticalShip.Side.Sides => TacticalShip.Side.Sides,
            (int)TacticalShip.Side.Rear => TacticalShip.Side.Rear,
            (int)TacticalShip.Side.Any => TacticalShip.Side.Any,
            _ => TacticalShip.Side.Front
        };
    }

    private static string DisFacingLabel(TacticalShip.Side facing) => facing switch
    {
        TacticalShip.Side.Front => "FX (Forward)",
        TacticalShip.Side.Sides => "LS/RS (Sides)",
        TacticalShip.Side.Rear => "AF (Rear)",
        _ => "360° (All)"
    };

    // --- Conversión a DTO ---

    private ShipDesignDto DisToDto(
        ShipBlueprint bp,
        MajorCivilization civ,
        Universe u,
        string folder,
        int activeCount,
        ShipBlueprint? suggested)
    {
        int fleetCount = 0;
        foreach (var fleet in civ.fleets)
            fleetCount += fleet.GetShipsCountByBlueprint(bp);

        float totalSpace = bp.GetHullTotalSpace(civ);
        float availSpace = bp.GetAvailableSpace();
        float usedSpace = Math.Max(0f, totalSpace - availSpace);
        float maxRange = bp.weapons.Count > 0 ? bp.weapons.Max(w => w.Range) : 0f;

        var specials = new List<ShipDesignEquippedModuleDto>(bp.specials.Count);
        for (int i = 0; i < bp.specials.Count; i++)
            specials.Add(DisEquippedModuleDto(bp.specials[i], bp, civ, i));

        var weapons = new List<ShipDesignEquippedWeaponDto>(bp.weapons.Count);
        for (int i = 0; i < bp.weapons.Count; i++)
            weapons.Add(DisEquippedWeaponDto(bp.weapons[i], bp, i));

        ShipDesignUpgradePreviewDto? upgDto = null;
        if (suggested != null)
        {
            upgDto = DisUpgradePreviewToDto(suggested, bp.GetUpgradedName(), civ, u);
        }

        string icon = "";
        try { icon = bp.GetIcon(folder, "holographic") ?? ""; } catch { }

        return new ShipDesignDto(
            Id: bp.ID,
            Name: DisLoc(bp.GetName(), bp.name),
            BaseName: DisLoc(bp.GetName(withoutVersion: true), bp.name),
            UpgradedName: DisLoc(bp.GetUpgradedName(), bp.name),
            ProgressId: bp.progressId,
            HullKey: bp.hull.key,
            HullName: DisLoc(bp.hull.GetName(), bp.hull.key),
            HullFlagType: bp.hull.flagType ?? "",
            HullClass: bp.hull.hullClass,
            Icon: icon,
            Model: bp.model ?? "",
            ModelIdx: bp.modelIdx,
            DecalIdx: bp.decalIdx,
            Profile: (int)bp.profile,
            ProfileKey: bp.profile.ToString(),
            ProfileName: DisLoc("FE_" + bp.profile, bp.profile.ToString()),
            ProfileIcon: "assets/tactical/" + bp.profile + ".png",
            UseTemplate: bp.useTemplate,
            IsObsolete: bp.IsObsolete(),
            IsNew: bp.isNew,
            FleetCount: fleetCount,
            TotalScrapValue: fleetCount * bp.GetScrapValue(),
            CanScrap: !bp.IsObsolete() && activeCount > 1,
            SpecialSlotsMax: bp.hull.specialSlots,
            WeaponSlotsMax: bp.hull.weaponSlots,
            ProductionCost: bp.GetProductionCost(u),
            MaintenanceCost: bp.GetMaintenanceCost(),
            SupportCost: bp.GetSupportCost(),
            TotalSpace: totalSpace,
            UsedSpace: usedSpace,
            AvailableSpace: availSpace,
            AttackRating: bp.GetAttackRating(),
            DefenseRating: bp.GetDefenseRating(),
            TotalHull: bp.GetTotalHull(),
            ArmorResilience: bp.GetArmorResilience(),
            ShieldStrength: bp.GetShieldStrength(),
            ShieldAbsorption: bp.GetShieldDamageReduction(),
            TravelSpeed: bp.engine != null ? bp.GetTravelSpeed() : 0f,
            CombatSpeed: bp.GetCombatSpeed(),
            AverageWeaponDamage: bp.GetAverageWeaponDamage(),
            BeamAttack: bp.GetBeamAttack(),
            BeamDefense: bp.GetBeamDefense(),
            MissileDefense: bp.GetMissileDefense(),
            PointDefenseEffectiveness: bp.GetPointDefenseEffectiveness(ShipBlueprint.SHIP_DUMMY_MISSILE_BEAM_DEFENSE, ShipBlueprint.SHIP_DUMMY_MISSILE_HP),
            PayloadValue: bp.GetPayloadValue(),
            MaxWeaponRange: maxRange,
            Engine: bp.engine != null ? DisEquippedModuleDto(bp.engine, bp, civ, 0) : null,
            Armor: bp.armor != null ? DisEquippedModuleDto(bp.armor, bp, civ, 1) : null,
            Computer: bp.computer != null ? DisEquippedModuleDto(bp.computer, bp, civ, 2) : null,
            Shield: bp.shield != null ? DisEquippedModuleDto(bp.shield, bp, civ, 3) : null,
            Specials: specials,
            Weapons: weapons,
            HasUpgrade: upgDto != null,
            SuggestedUpgrade: upgDto);
    }

    private ShipDesignUpgradePreviewDto DisUpgradePreviewToDto(ShipBlueprint sug, string upgradedName, MajorCivilization civ, Universe u)
    {
        float totalSpace = sug.GetHullTotalSpace(civ);
        float usedSpace = Math.Max(0f, totalSpace - sug.GetAvailableSpace());
        float maxRange = sug.weapons.Count > 0 ? sug.weapons.Max(w => w.Range) : 0f;

        var specials = new List<ShipDesignEquippedModuleDto>(sug.specials.Count);
        for (int i = 0; i < sug.specials.Count; i++)
            specials.Add(DisEquippedModuleDto(sug.specials[i], sug, civ, i));

        var weapons = new List<ShipDesignEquippedWeaponDto>(sug.weapons.Count);
        for (int i = 0; i < sug.weapons.Count; i++)
            weapons.Add(DisEquippedWeaponDto(sug.weapons[i], sug, i));

        return new ShipDesignUpgradePreviewDto(
            UpgradedName: DisLoc(upgradedName, sug.GetName()),
            ProductionCost: sug.GetProductionCost(u),
            MaintenanceCost: sug.GetMaintenanceCost(),
            TotalSpace: totalSpace,
            UsedSpace: usedSpace,
            AttackRating: sug.GetAttackRating(),
            DefenseRating: sug.GetDefenseRating(),
            TotalHull: sug.GetTotalHull(),
            ArmorResilience: sug.GetArmorResilience(),
            ShieldStrength: sug.GetShieldStrength(),
            ShieldAbsorption: sug.GetShieldDamageReduction(),
            TravelSpeed: sug.engine != null ? sug.GetTravelSpeed() : 0f,
            CombatSpeed: sug.GetCombatSpeed(),
            AverageWeaponDamage: sug.GetAverageWeaponDamage(),
            BeamAttack: sug.GetBeamAttack(),
            BeamDefense: sug.GetBeamDefense(),
            MissileDefense: sug.GetMissileDefense(),
            PointDefenseEffectiveness: sug.GetPointDefenseEffectiveness(ShipBlueprint.SHIP_DUMMY_MISSILE_BEAM_DEFENSE, ShipBlueprint.SHIP_DUMMY_MISSILE_HP),
            PayloadValue: sug.GetPayloadValue(),
            MaxWeaponRange: maxRange,
            Engine: sug.engine != null ? DisEquippedModuleDto(sug.engine, sug, civ, 0) : null,
            Armor: sug.armor != null ? DisEquippedModuleDto(sug.armor, sug, civ, 1) : null,
            Computer: sug.computer != null ? DisEquippedModuleDto(sug.computer, sug, civ, 2) : null,
            Shield: sug.shield != null ? DisEquippedModuleDto(sug.shield, sug, civ, 3) : null,
            Specials: specials,
            Weapons: weapons);
    }

    private ShipDesignEquippedModuleDto DisEquippedModuleDto(ShipModule m, ShipBlueprint bp, MajorCivilization civ, int slotIndex)
    {
        float size = m.GetSize(bp.hull) * civ.GetMiniaturizationSpaceModifier(m);
        float cost = (float)Math.Floor(m.GetCost(bp.hull) * civ.GetMiniaturizationCostModifier(m));
        return new ShipDesignEquippedModuleDto(
            SlotIndex: slotIndex,
            Key: m.key,
            Name: DisLoc(m.GetName(), m.key),
            Description: DisLoc(m.GetDescription(), ""),
            Icon: m.GetIcon() ?? m.icon ?? "",
            SlotKey: m.slot?.key ?? "",
            SubType: m.subType ?? "",
            Category: m.category ?? "",
            Size: size,
            Cost: cost,
            IsUnique: m.isUnique,
            TacticalStats: DisReadModuleStats(m, null));
    }

    private ShipDesignEquippedWeaponDto DisEquippedWeaponDto(WeaponSlot ws, ShipBlueprint bp, int slotIndex)
    {
        var m = ws.module;
        bool hasFacing = m.weaponType != null && m.weaponType.hasFacing && !ws.IsPointDefense();
        var facing = hasFacing ? ws.facing : TacticalShip.Side.Any;
        return new ShipDesignEquippedWeaponDto(
            SlotIndex: slotIndex,
            ModuleKey: m.key,
            Name: DisLoc(m.GetName(), m.key),
            Description: DisLoc(m.GetDescription(), ""),
            Icon: m.GetIcon() ?? m.icon ?? "",
            SubType: m.subType ?? "",
            Count: ws.count,
            Facing: (int)facing,
            FacingLabel: DisFacingLabel(facing),
            HasFacing: m.weaponType != null && m.weaponType.hasFacing,
            EnabledMods: ws.enabledMods.Where(em => em != null).Select(em => em.key).ToList(),
            EnabledModNames: ws.enabledMods.Where(em => em != null).Select(em => DisLoc(em.GetName(), em.key)).ToList(),
            Dps: DisCazas(m)?.Dps * ws.count ?? ws.DPS,
            Range: ws.Range,
            Cost: bp.GetCostWithMods(ws),
            Size: bp.GetSizeWithMods(ws),
            TacticalStats: DisReadModuleStats(m, ws));
    }

    /// Bahías de cazas y drones de reparación: el módulo no tiene daño propio. El juego suma las armas de la nave que lanza por las que
    /// salen de cada bahía (SWFShipBlueprintManagement.FillPopupModuleDetailsPanel). Null en los demás módulos.
    private (float Dps, float Hull)? DisCazas(ShipModule m)
    {
        if (m.weaponType is not { dronesPerGroup: > 0 } wt) return null;
        bool repair = m.key == "shipmodule_automated_repair_unit";
        var tipo = wt.GetFighterType();
        if (!repair && tipo == ShipHullType.SquadronType.NONE) return null;
        var caza = RequireLocalCiv().availableBaseBlueprints.Find(b => !b.IsObsolete()
            && (repair ? b.template.key == ShipBlueprintTemplate.REPAIR_DRONE : b.template.key != ShipBlueprintTemplate.REPAIR_DRONE && b.hull.fighterSquadron == tipo));
        if (caza == null) return null;
        float dps = caza.weapons.Where(w => w.module.subType is "shipmodulesubtype_cannon" or "shipmodulesubtype_beam" or "shipmodulesubtype_bomb" or "shipmodulesubtype_repair_cannon")
            .Sum(w => w.DPS * wt.dronesPerGroup);
        return (dps, caza.GetTotalHull());
    }

    private List<List<MpRunDto>> DisReadModuleStats(ShipModule m, WeaponSlot? ws)
    {
        var result = new List<List<MpRunDto>>();
        try
        {
            var raw = ws != null ? m.GetTacticalStats(fullInfo: false, ws) : m.GetTacticalStats(fullInfo: false);
            if (raw != null)
            {
                foreach (var s in raw)
                {
                    if (!string.IsNullOrWhiteSpace(s))
                        result.Add(MpRich(LocalizeOrRaw(s)));
                }
            }
            if (DisCazas(m) is { } cazas)
            {
                var se = StringEnrichment.Get();
                result.Add(MpRich(StringEnrichment.Format(se.GetLoc("TOOLTIP_STAT_LINKS_damage"), cazas.Dps.ToString("0.##"))));
                result.Add(MpRich(StringEnrichment.Format(se.GetLoc("TOOLTIP_STAT_LINKS_hp"), cazas.Hull)));
            }
        }
        catch { }
        return result;
    }

    private static ShipDesignOptionItemDto DisProfileOption(TacticalSquadron.Profile p) =>
        new((int)p, p.ToString(), DisLoc("FE_" + p, p.ToString()), "assets/tactical/" + p + ".png");

    private static string DisLoc(string? keyOrText, string fallback)
    {
        if (string.IsNullOrWhiteSpace(keyOrText)) return fallback;
        string s = LocalizeOrRaw(keyOrText);
        if (string.IsNullOrWhiteSpace(s) || s == keyOrText && s.StartsWith("FE_"))
            return fallback;
        return s;
    }
}
