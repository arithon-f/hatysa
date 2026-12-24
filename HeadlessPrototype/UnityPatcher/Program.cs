using System.Reflection;
using Mono.Cecil;
using Mono.Cecil.Cil;
using MooHeadless.Bridge;

if (args.Length != 2)
{
    Console.Error.WriteLine("Usage: UnityPatcher <game Managed folder> <output folder>");
    return 2;
}
string managedDir = args[0], outDir = args[1];
Directory.CreateDirectory(outDir);

PatchUnityEngine(managedDir, outDir);
SanitizeFirstpass(managedDir, outDir);
SanitizeAssemblyCSharp(managedDir, outDir);
MakeAnyCpu(managedDir, outDir, "GalaxyCSharp.dll");
MakeAnyCpu(managedDir, outDir, "Tobii.EyeX.Client.Net20.dll");
return 0;

static void PatchUnityEngine(string managedDir, string outDir)
{
    string srcDll = Path.Combine(managedDir, "UnityEngine.dll");
    string dstDll = Path.Combine(outDir, "UnityEngine.dll");

    var resolver = new DefaultAssemblyResolver();
    resolver.AddSearchDirectory(managedDir);

    using var asm = AssemblyDefinition.ReadAssembly(srcDll, new ReaderParameters { AssemblyResolver = resolver });
    var mod = asm.MainModule;
    int patchedCount = 0;

    void Redirect(string unityType, string methodName, string bridgeMethodName, int? paramCount = null, string? firstParamType = null)
    {
        var typeDef = mod.GetType(unityType) ?? throw new Exception($"Type not found: {unityType}");
        var targets = typeDef.Methods.Where(m =>
            m.Name == methodName
            && (!paramCount.HasValue || m.Parameters.Count == paramCount.Value)
            && (firstParamType == null || (m.Parameters.Count > 0 && m.Parameters[0].ParameterType.FullName == firstParamType))).ToList();
        if (targets.Count == 0)
            throw new Exception($"Method not found: {unityType}.{methodName} (params={paramCount})");

        var bridgeMi = typeof(HeadlessUnityBridge).GetMethod(bridgeMethodName, BindingFlags.Public | BindingFlags.Static)
            ?? throw new Exception($"Bridge method not found: {bridgeMethodName}");
        var bridgeRef = mod.ImportReference(bridgeMi);

        foreach (var m in targets)
        {
            m.ImplAttributes &= ~Mono.Cecil.MethodImplAttributes.InternalCall;
            m.ImplAttributes &= ~Mono.Cecil.MethodImplAttributes.Native;
            m.ImplAttributes &= ~Mono.Cecil.MethodImplAttributes.Runtime;
            m.Body = new Mono.Cecil.Cil.MethodBody(m);
            var il = m.Body.GetILProcessor();

            int expectedArgs = bridgeMi.GetParameters().Length;
            if (!m.IsStatic && expectedArgs == m.Parameters.Count + 1)
                il.Append(il.Create(OpCodes.Ldarg_0));
            for (int i = 0; i < m.Parameters.Count; i++)
                il.Append(il.Create(OpCodes.Ldarg, m.Parameters[i]));
            il.Append(il.Create(OpCodes.Call, bridgeRef));
            if (m.ReturnType.FullName != "System.Void" && bridgeMi.ReturnType == typeof(object) && m.ReturnType.FullName != "System.Object")
                il.Append(il.Create(OpCodes.Castclass, m.ReturnType));
            il.Append(il.Create(OpCodes.Ret));
            patchedCount++;
        }
    }

    // Debug
    Redirect("UnityEngine.Debug", "Internal_Log", nameof(HeadlessUnityBridge.InternalLog), 3);
    Redirect("UnityEngine.Debug", "Internal_LogException", nameof(HeadlessUnityBridge.InternalLogException), 2);
    Redirect("UnityEngine.Debug", "get_isDebugBuild", nameof(HeadlessUnityBridge.GetIsDebugBuild), 0);

    // Application
    Redirect("UnityEngine.Application", "get_streamingAssetsPath", nameof(HeadlessUnityBridge.GetStreamingAssetsPath), 0);
    Redirect("UnityEngine.Application", "get_dataPath", nameof(HeadlessUnityBridge.GetDataPath), 0);
    Redirect("UnityEngine.Application", "get_persistentDataPath", nameof(HeadlessUnityBridge.GetPersistentDataPath), 0);
    Redirect("UnityEngine.Application", "get_platform", nameof(HeadlessUnityBridge.GetPlatform), 0);
    Redirect("UnityEngine.Application", "Quit", nameof(HeadlessUnityBridge.Quit), 0);

    // Time
    Redirect("UnityEngine.Time", "get_realtimeSinceStartup", nameof(HeadlessUnityBridge.GetRealtimeSinceStartup), 0);
    Redirect("UnityEngine.Time", "get_deltaTime", nameof(HeadlessUnityBridge.GetDeltaTime), 0);
    Redirect("UnityEngine.Time", "get_time", nameof(HeadlessUnityBridge.GetTime), 0);

    // PlayerPrefs
    Redirect("UnityEngine.PlayerPrefs", "TrySetInt", nameof(HeadlessUnityBridge.TrySetInt), 2);
    Redirect("UnityEngine.PlayerPrefs", "TrySetFloat", nameof(HeadlessUnityBridge.TrySetFloat), 2);
    Redirect("UnityEngine.PlayerPrefs", "TrySetSetString", nameof(HeadlessUnityBridge.TrySetString), 2);
    Redirect("UnityEngine.PlayerPrefs", "GetInt", nameof(HeadlessUnityBridge.GetInt), 2);
    Redirect("UnityEngine.PlayerPrefs", "GetFloat", nameof(HeadlessUnityBridge.GetFloat), 2);
    Redirect("UnityEngine.PlayerPrefs", "GetString", nameof(HeadlessUnityBridge.GetString), 2);
    Redirect("UnityEngine.PlayerPrefs", "HasKey", nameof(HeadlessUnityBridge.HasKey), 1);
    Redirect("UnityEngine.PlayerPrefs", "DeleteKey", nameof(HeadlessUnityBridge.DeleteKey), 1);
    Redirect("UnityEngine.PlayerPrefs", "DeleteAll", nameof(HeadlessUnityBridge.DeleteAll), 0);
    Redirect("UnityEngine.PlayerPrefs", "Save", nameof(HeadlessUnityBridge.SavePrefs), 0);

    // Random
    Redirect("UnityEngine.Random", "get_seed", nameof(HeadlessUnityBridge.GetRandomSeed), 0);
    Redirect("UnityEngine.Random", "set_seed", nameof(HeadlessUnityBridge.SetRandomSeed), 1);
    Redirect("UnityEngine.Random", "get_value", nameof(HeadlessUnityBridge.GetRandomValue), 0);
    Redirect("UnityEngine.Random", "Range", nameof(HeadlessUnityBridge.RandomRangeFloat), 2, "System.Single");
    Redirect("UnityEngine.Random", "RandomRangeInt", nameof(HeadlessUnityBridge.RandomRangeInt), 2);

    // Object & StackTraceUtility
    Redirect("UnityEngine.Object", "CompareBaseObjects", nameof(HeadlessUnityBridge.CompareBaseObjects), 2);
    Redirect("UnityEngine.Object", "DoesObjectWithInstanceIDExist", nameof(HeadlessUnityBridge.DoesObjectWithInstanceIDExist), 1);
    Redirect("UnityEngine.StackTraceUtility", "ExtractStackTrace", nameof(HeadlessUnityBridge.ExtractStackTrace), 0);

    // Resources & TextAsset
    Redirect("UnityEngine.Resources", "Load", nameof(HeadlessUnityBridge.ResourcesLoad), 2);
    Redirect("UnityEngine.TextAsset", "get_text", nameof(HeadlessUnityBridge.GetTextAssetText), 0);
    Redirect("UnityEngine.TextAsset", "get_bytes", nameof(HeadlessUnityBridge.GetTextAssetBytes), 0);

    // AssetBundle
    Redirect("UnityEngine.AssetBundle", "CreateFromFile", nameof(HeadlessUnityBridge.CreateAssetBundleFromFile), 1, "System.String");
    Redirect("UnityEngine.AssetBundle", "GetAllAssetNames", nameof(HeadlessUnityBridge.GetAllAssetNames), 0);

    asm.Write(dstDll);
    Console.WriteLine($"Patched {patchedCount} UnityEngine methods -> {dstDll}");
}

static void SanitizeAssemblyCSharp(string managedDir, string outDir)
{
    string srcDll = Path.Combine(managedDir, "Assembly-CSharp.dll");
    string dstDll = Path.Combine(outDir, "Assembly-CSharp.dll");

    var resolver = new DefaultAssemblyResolver();
    resolver.AddSearchDirectory(outDir);
    resolver.AddSearchDirectory(managedDir);

    using var asm = AssemblyDefinition.ReadAssembly(srcDll, new ReaderParameters { AssemblyResolver = resolver });
    var mod = asm.MainModule;

    // Index all TypeDefinitions (including nested) by FullName
    var typeMap = new Dictionary<string, TypeDefinition>();
    void IndexType(TypeDefinition td)
    {
        typeMap[td.FullName] = td;
        foreach (var nt in td.NestedTypes) IndexType(nt);
    }
    foreach (var td in mod.Types) IndexType(td);

    bool IsSelfRef(IMetadataScope? scope) =>
        (scope is AssemblyNameReference anr && (anr.Name == "Assembly-CSharp" || anr.Name == "Assembly-CSharp.dll"))
        || (scope is ModuleReference mref && (mref.Name == "Assembly-CSharp" || mref.Name == "Assembly-CSharp.dll"));

    int fixedSelfTypes = 0, fixedFields = 0, fixedMethods = 0, fixedStaticFields = 0, fixedBranches = 0;

    TypeReference FixTypeRef(TypeReference tr)
    {
        if (tr == null) return tr!;
        if (tr is TypeDefinition) return tr;
        if (tr is GenericParameter) return tr;

        if (tr is GenericInstanceType git)
        {
            var newElem = FixTypeRef(git.ElementType);
            bool changed = !ReferenceEquals(newElem, git.ElementType);
            var newArgs = new TypeReference[git.GenericArguments.Count];
            for (int i = 0; i < git.GenericArguments.Count; i++)
            {
                newArgs[i] = FixTypeRef(git.GenericArguments[i]);
                if (!ReferenceEquals(newArgs[i], git.GenericArguments[i])) changed = true;
            }
            if (!changed) return tr;
            var ng = new GenericInstanceType(newElem);
            foreach (var a in newArgs) ng.GenericArguments.Add(a);
            return ng;
        }
        if (tr is ArrayType at)
        {
            var ne = FixTypeRef(at.ElementType);
            if (ReferenceEquals(ne, at.ElementType)) return tr;
            return at.IsVector ? new ArrayType(ne) : new ArrayType(ne, at.Rank);
        }
        if (tr is ByReferenceType brt)
        {
            var ne = FixTypeRef(brt.ElementType);
            return ReferenceEquals(ne, brt.ElementType) ? tr : new ByReferenceType(ne);
        }
        if (tr is PointerType pt)
        {
            var ne = FixTypeRef(pt.ElementType);
            return ReferenceEquals(ne, pt.ElementType) ? tr : new PointerType(ne);
        }

        // Check if this is a broken TypeReference pointing to Assembly-CSharp.dll (or self)
        if (IsSelfRef(tr.Scope) && typeMap.TryGetValue(tr.FullName, out var localTd))
        {
            fixedSelfTypes++;
            return localTd;
        }
        // Also fix nested TypeReferences whose declaring type is self-referenced
        if (tr.DeclaringType != null && typeMap.TryGetValue(tr.FullName, out var localNested) && IsSelfRef(GetRootScope(tr)))
        {
            fixedSelfTypes++;
            return localNested;
        }
        return tr;
    }

    IMetadataScope? GetRootScope(TypeReference tr)
    {
        while (tr.DeclaringType != null) tr = tr.DeclaringType;
        return tr.Scope;
    }

    // Resolve a field up the inheritance chain of a local TypeDefinition
    FieldReference? FixFieldRef(FieldReference fr)
    {
        var fixedDecl = FixTypeRef(fr.DeclaringType);
        var fixedFType = FixTypeRef(fr.FieldType);

        // If declaring type is in our module (or GenericInstance of our module), verify the field actually exists on it; if not, walk BaseType!
        TypeDefinition? declTd = fixedDecl is TypeDefinition td0 ? td0 : (fixedDecl is GenericInstanceType git0 && git0.ElementType is TypeDefinition td1 ? td1 : null);
        if (declTd != null)
        {
            var direct = declTd.Fields.FirstOrDefault(f => f.Name == fr.Name);
            if (direct != null)
            {
                if (fixedDecl is GenericInstanceType gitDecl)
                {
                    if (!ReferenceEquals(fixedDecl, fr.DeclaringType) || !ReferenceEquals(fixedFType, fr.FieldType))
                    {
                        fixedFields++;
                        return new FieldReference(direct.Name, direct.FieldType, gitDecl);
                    }
                    return fr;
                }
                if (fr is not FieldDefinition)
                {
                    fixedFields++;
                    return direct;
                }
                return fr;
            }

            // Walk base types!
            TypeReference? curBase = declTd.BaseType;
            while (curBase != null)
            {
                curBase = FixTypeRef(curBase);
                TypeDefinition? baseTd = curBase is TypeDefinition btd0 ? btd0 : (curBase is GenericInstanceType bgit && bgit.ElementType is TypeDefinition btd1 ? btd1 : null);
                if (baseTd == null) break;
                var bf = baseTd.Fields.FirstOrDefault(f => f.Name == fr.Name);
                if (bf != null)
                {
                    fixedFields++;
                    return curBase is GenericInstanceType bgit2
                        ? new FieldReference(bf.Name, bf.FieldType, bgit2)
                        : bf;
                }
                curBase = baseTd.BaseType;
            }
        }
        return fr;
    }

    MethodReference FixMethodRef(MethodReference mr)
    {
        if (mr is GenericInstanceMethod gim)
        {
            var newElem = FixMethodRef(gim.ElementMethod);
            bool changed = !ReferenceEquals(newElem, gim.ElementMethod);
            var newArgs = new TypeReference[gim.GenericArguments.Count];
            for (int i = 0; i < gim.GenericArguments.Count; i++)
            {
                newArgs[i] = FixTypeRef(gim.GenericArguments[i]);
                if (!ReferenceEquals(newArgs[i], gim.GenericArguments[i])) changed = true;
            }
            if (!changed) return mr;
            var ngim = new GenericInstanceMethod(newElem);
            foreach (var a in newArgs) ngim.GenericArguments.Add(a);
            return ngim;
        }

        var fixedDecl = FixTypeRef(mr.DeclaringType);
        var fixedRet = FixTypeRef(mr.ReturnType);
        bool paramChanged = false;
        var fixedParams = new List<TypeReference>(mr.Parameters.Count);
        foreach (var p in mr.Parameters)
        {
            var fp = FixTypeRef(p.ParameterType);
            if (!ReferenceEquals(fp, p.ParameterType)) paramChanged = true;
            fixedParams.Add(fp);
        }

        TypeDefinition? declTd = fixedDecl is TypeDefinition td0 ? td0 : (fixedDecl is GenericInstanceType git0 && git0.ElementType is TypeDefinition td1 ? td1 : null);
        if (declTd != null && mr is not MethodDefinition)
        {
            bool MatchesSig(MethodDefinition md) =>
                md.Name == mr.Name && md.Parameters.Count == mr.Parameters.Count && md.GenericParameters.Count == mr.GenericParameters.Count
                && Enumerable.Range(0, md.Parameters.Count).All(i => md.Parameters[i].ParameterType.FullName == fixedParams[i].FullName || md.Parameters[i].ParameterType.IsGenericParameter);

            var direct = declTd.Methods.FirstOrDefault(MatchesSig);
            if (direct != null)
            {
                fixedMethods++;
                if (fixedDecl is GenericInstanceType gitDecl)
                {
                    var nmr = new MethodReference(direct.Name, direct.ReturnType, gitDecl)
                    {
                        HasThis = direct.HasThis,
                        ExplicitThis = direct.ExplicitThis,
                        CallingConvention = direct.CallingConvention
                    };
                    foreach (var gp in direct.GenericParameters) nmr.GenericParameters.Add(new GenericParameter(gp.Name, nmr));
                    foreach (var p in direct.Parameters) nmr.Parameters.Add(new ParameterDefinition(p.ParameterType));
                    return nmr;
                }
                return direct;
            }

            // Walk base types if method is actually declared on a base class
            TypeReference? curBase = declTd.BaseType;
            while (curBase != null)
            {
                curBase = FixTypeRef(curBase);
                TypeDefinition? baseTd = curBase is TypeDefinition btd0 ? btd0 : (curBase is GenericInstanceType bgit && bgit.ElementType is TypeDefinition btd1 ? btd1 : null);
                if (baseTd == null) break;
                var bm = baseTd.Methods.FirstOrDefault(MatchesSig);
                if (bm != null)
                {
                    fixedMethods++;
                    if (curBase is GenericInstanceType bgit2)
                    {
                        var nmr = new MethodReference(bm.Name, bm.ReturnType, bgit2)
                        {
                            HasThis = bm.HasThis,
                            ExplicitThis = bm.ExplicitThis,
                            CallingConvention = bm.CallingConvention
                        };
                        foreach (var gp in bm.GenericParameters) nmr.GenericParameters.Add(new GenericParameter(gp.Name, nmr));
                        foreach (var p in bm.Parameters) nmr.Parameters.Add(new ParameterDefinition(p.ParameterType));
                        return nmr;
                    }
                    return bm;
                }
                curBase = baseTd.BaseType;
            }
        }

        if (!ReferenceEquals(fixedDecl, mr.DeclaringType) || !ReferenceEquals(fixedRet, mr.ReturnType) || paramChanged)
        {
            fixedMethods++;
            var nmr = new MethodReference(mr.Name, fixedRet, fixedDecl)
            {
                HasThis = mr.HasThis,
                ExplicitThis = mr.ExplicitThis,
                CallingConvention = mr.CallingConvention
            };
            foreach (var gp in mr.GenericParameters) nmr.GenericParameters.Add(new GenericParameter(gp.Name, nmr));
            foreach (var fp in fixedParams) nmr.Parameters.Add(new ParameterDefinition(fp));
            return nmr;
        }
        return mr;
    }

    void ProcessType(TypeDefinition td)
    {
        if (td.BaseType != null) td.BaseType = FixTypeRef(td.BaseType);
        foreach (var f in td.Fields) f.FieldType = FixTypeRef(f.FieldType);
        foreach (var m in td.Methods)
        {
            m.ReturnType = FixTypeRef(m.ReturnType);
            foreach (var p in m.Parameters) p.ParameterType = FixTypeRef(p.ParameterType);
            if (!m.HasBody) continue;

            foreach (var v in m.Body.Variables) v.VariableType = FixTypeRef(v.VariableType);
            foreach (var eh in m.Body.ExceptionHandlers)
                if (eh.CatchType != null) eh.CatchType = FixTypeRef(eh.CatchType);

            foreach (var ins in m.Body.Instructions)
            {
                if (ins.Operand is FieldReference fr)
                {
                    var nfr = FixFieldRef(fr);
                    if (nfr != null) ins.Operand = nfr;
                    // Fix ExpectedStaticField (e.g. Leader.RANDOM_SELECTION)
                    if ((ins.OpCode == OpCodes.Ldsfld || ins.OpCode == OpCodes.Stsfld || ins.OpCode == OpCodes.Ldsflda)
                        && ins.Operand is FieldDefinition fd && !fd.IsStatic)
                    {
                        fd.Attributes |= Mono.Cecil.FieldAttributes.Static;
                        fixedStaticFields++;
                    }
                }
                else if (ins.Operand is MethodReference mr)
                {
                    ins.Operand = FixMethodRef(mr);
                }
                else if (ins.Operand is TypeReference tr)
                {
                    ins.Operand = FixTypeRef(tr);
                }
            }

            // Fix BranchOutOfTry: if a br/br.s inside a try block targets outside that try block, convert to leave!
            if (m.Body.HasExceptionHandlers)
            {
                foreach (var eh in m.Body.ExceptionHandlers)
                {
                    int tryStartIdx = m.Body.Instructions.IndexOf(eh.TryStart);
                    int tryEndIdx = eh.TryEnd != null ? m.Body.Instructions.IndexOf(eh.TryEnd) : m.Body.Instructions.Count;
                    for (int idx = tryStartIdx; idx < tryEndIdx; idx++)
                    {
                        var ins = m.Body.Instructions[idx];
                        if ((ins.OpCode == OpCodes.Br || ins.OpCode == OpCodes.Br_S) && ins.Operand is Instruction target)
                        {
                            int targetIdx = m.Body.Instructions.IndexOf(target);
                            if (targetIdx < tryStartIdx || targetIdx >= tryEndIdx)
                            {
                                ins.OpCode = OpCodes.Leave;
                                fixedBranches++;
                            }
                        }
                    }
                }
            }
        }
        foreach (var nt in td.NestedTypes) ProcessType(nt);
    }

    foreach (var td in mod.Types) ProcessType(td);

    // Patch ProtoBufModelBuilder.Build() to call HeadlessUnityBridge.SafeGetTypes instead of Assembly.GetTypes()
    // so unused Scaleform UI classes (e.g. Scaleform.SFCamera) don't abort type scanning on .NET 11.
    var pmb = mod.GetType("Backend.Core.ProtoBufModelBuilder");
    var buildMethod = pmb?.Methods.FirstOrDefault(m => m.Name == "Build");
    if (buildMethod != null && buildMethod.HasBody)
    {
        var safeGetTypesRef = mod.ImportReference(typeof(HeadlessUnityBridge).GetMethod(nameof(HeadlessUnityBridge.SafeGetTypes))!);
        foreach (var ins in buildMethod.Body.Instructions)
        {
            if ((ins.OpCode == OpCodes.Callvirt || ins.OpCode == OpCodes.Call)
                && ins.Operand is MethodReference mr && mr.Name == "GetTypes" && mr.DeclaringType.FullName == "System.Reflection.Assembly")
            {
                ins.OpCode = OpCodes.Call;
                ins.Operand = safeGetTypesRef;
            }
        }
    }

    // System.Random de .NET no da la misma secuencia que el de Mono/Unity con la misma semilla: la galaxia de una semilla
    // salía distinta a la del juego original. Cada «new System.Random(...)» pasa a MonoRandom (UnityBridge/MonoRandom.cs).
    // Así está el motor instalado; MOO_MONO_RANDOM=0 lo deja con el azar de .NET.
    if (Environment.GetEnvironmentVariable("MOO_MONO_RANDOM") != "0") {
    var monoCtor0 = mod.ImportReference(typeof(MonoRandom).GetConstructor(Type.EmptyTypes)!);
    var monoCtor1 = mod.ImportReference(typeof(MonoRandom).GetConstructor(new[] { typeof(int) })!);
    int fixedRandoms = 0;
    void PatchRandoms(TypeDefinition td)
    {
        foreach (var m in td.Methods.Where(m => m.HasBody))
            foreach (var ins in m.Body.Instructions)
                if (ins.OpCode == OpCodes.Newobj && ins.Operand is MethodReference ctor && ctor.DeclaringType.FullName == "System.Random")
                {
                    ins.Operand = ctor.Parameters.Count == 0 ? monoCtor0 : ctor.Parameters.Count == 1 && ctor.Parameters[0].ParameterType.FullName == "System.Int32"
                        ? monoCtor1 : throw new Exception($"System.Random ctor inesperado en {m.FullName}");
                    fixedRandoms++;
                }
        foreach (var nt in td.NestedTypes) PatchRandoms(nt);
    }
    foreach (var td in mod.Types) PatchRandoms(td);
    Console.WriteLine($"System.Random -> MonoRandom: {fixedRandoms}");
    }

    // Bonos de líder «vs Antarans and monsters»: el código busca «..._altarans_monsters» y los datos dicen «..._antarans_monsters»,
    // así que nunca valían. Además solo preguntaba por MonsterCivilization, que no incluye a los Antarans.
    var leaderBonus = mod.GetType("Backend.Leaders.LeaderBonus");
    int fixedKeys = 0, fixedChecks = 0;
    foreach (var ins in leaderBonus.Methods.Single(m => m.Name == ".cctor").Body.Instructions)
        if (ins.OpCode == OpCodes.Ldstr && ins.Operand is string key && key.EndsWith("_altarans_monsters"))
        {
            ins.Operand = key.Replace("_altarans_", "_antarans_");
            fixedKeys++;
        }
    var monsters = mod.GetType("Backend.Civilizations.MonsterCivilization");
    var isAntaranOrMonster = new MethodDefinition("IsAntaranOrMonster", Mono.Cecil.MethodAttributes.Public | Mono.Cecil.MethodAttributes.Static | Mono.Cecil.MethodAttributes.HideBySig, mod.TypeSystem.Object);
    isAntaranOrMonster.Parameters.Add(new ParameterDefinition("civ", Mono.Cecil.ParameterAttributes.None, mod.TypeSystem.Object));
    var g = isAntaranOrMonster.Body.GetILProcessor();
    var end = g.Create(OpCodes.Ret);
    foreach (var i in new[] { g.Create(OpCodes.Ldarg_0), g.Create(OpCodes.Isinst, monsters), g.Create(OpCodes.Dup), g.Create(OpCodes.Brtrue, end),
                              g.Create(OpCodes.Pop), g.Create(OpCodes.Ldarg_0), g.Create(OpCodes.Isinst, mod.GetType("Backend.Civilizations.AntaranCivilization")), end })
        g.Append(i);
    leaderBonus.Methods.Add(isAntaranOrMonster);
    // Solo la primera pregunta de cada método: en CalculateAttackRating las siguientes son de la ameba
    foreach (var (type, method) in new[] { ("Backend.Tactical.TacticalShip", "GetLeaderBeamDefenseBonus"), ("Backend.Tactical.TacticalShip", "GetLeaderDamageBonus"),
                                           ("Backend.Fleets.ShipBlueprint", "CalculateAttackRating") })
    {
        var ins = mod.GetType(type).Methods.Single(m => m.Name == method).Body.Instructions.First(i => i.OpCode == OpCodes.Isinst && i.Operand == monsters);
        ins.OpCode = OpCodes.Call;
        ins.Operand = isAntaranOrMonster;
        fixedChecks++;
    }
    if (fixedKeys != 2) throw new Exception($"Claves altarans esperadas: 2, encontradas: {fixedKeys}");
    Console.WriteLine($"Leader bonuses vs Antarans and monsters: {fixedKeys} keys, {fixedChecks} checks");

    // Autobuild «Adaptive» (GameSession.Adaptive.cs): la elección del puente va antes que la lista de la plantilla
    {
        var m = mod.GetType("Backend.Settlements.Colony").Methods.Single(m => m.Name == "GetBuildableFromAutoBuildQueue");
        var il = m.Body.GetILProcessor();
        var first = m.Body.Instructions[0];
        var pop = il.Create(OpCodes.Pop);
        foreach (var i in new[] { il.Create(OpCodes.Ldarg_0), il.Create(OpCodes.Call, mod.ImportReference(typeof(HeadlessUnityBridge).GetMethod(nameof(HeadlessUnityBridge.PickAutobuild))!)),
                                  il.Create(OpCodes.Isinst, m.ReturnType), il.Create(OpCodes.Dup), il.Create(OpCodes.Brfalse, pop), il.Create(OpCodes.Ret), pop })
            il.InsertBefore(first, i);
        Console.WriteLine("Autobuild picker hooked");
    }

    // Remove bogus self-reference Assembly-CSharp.dll from AssemblyReferences and ModuleReferences
    var selfAsmRefs = mod.AssemblyReferences.Where(r => r.Name == "Assembly-CSharp" || r.Name == "Assembly-CSharp.dll").ToList();
    foreach (var sr in selfAsmRefs) mod.AssemblyReferences.Remove(sr);
    var selfModRefs = mod.ModuleReferences.Where(r => r.Name == "Assembly-CSharp" || r.Name == "Assembly-CSharp.dll").ToList();
    foreach (var smr in selfModRefs) mod.ModuleReferences.Remove(smr);

    asm.Write(dstDll);
    Console.WriteLine($"Sanitized Assembly-CSharp.dll -> {dstDll} (selfTypes={fixedSelfTypes}, fields={fixedFields}, methods={fixedMethods}, staticFields={fixedStaticFields}, branches={fixedBranches}, removedSelfRefs={selfAsmRefs.Count + selfModRefs.Count})");
}

static void SanitizeFirstpass(string managedDir, string outDir)
{
    string src = Path.Combine(managedDir, "Assembly-CSharp-firstpass.dll");
    string dst = Path.Combine(outDir, "Assembly-CSharp-firstpass.dll");
    var resolver = new DefaultAssemblyResolver();
    resolver.AddSearchDirectory(outDir);
    resolver.AddSearchDirectory(managedDir);
    using var asm = AssemblyDefinition.ReadAssembly(src, new ReaderParameters { AssemblyResolver = resolver });
    int fixedLayouts = 0;
    void FixLayout(TypeDefinition td)
    {
        // CoreCLR rejects SequentialLayout on reference classes inheriting from AutoLayout base classes (like MonoBehaviour)
        if (!td.IsValueType && td.BaseType != null && td.BaseType.FullName != "System.Object" && td.IsSequentialLayout)
        {
            td.Attributes = (td.Attributes & ~Mono.Cecil.TypeAttributes.LayoutMask) | Mono.Cecil.TypeAttributes.AutoLayout;
            fixedLayouts++;
        }
        foreach (var nt in td.NestedTypes) FixLayout(nt);
    }
    foreach (var td in asm.MainModule.Types) FixLayout(td);
    asm.Write(dst);
    Console.WriteLine($"Sanitized Assembly-CSharp-firstpass.dll -> {dst} (fixedLayouts={fixedLayouts})");
}

static void MakeAnyCpu(string managedDir, string outDir, string dllName)
{
    string src = Path.Combine(managedDir, dllName);
    string dst = Path.Combine(outDir, dllName);
    if (!File.Exists(src)) return;
    var resolver = new DefaultAssemblyResolver();
    resolver.AddSearchDirectory(outDir);
    resolver.AddSearchDirectory(managedDir);
    using var asm = AssemblyDefinition.ReadAssembly(src, new ReaderParameters { AssemblyResolver = resolver });
    asm.MainModule.Architecture = TargetArchitecture.I386;
    asm.MainModule.Attributes = ModuleAttributes.ILOnly;
    asm.Write(dst);
    Console.WriteLine($"Converted {dllName} to AnyCPU -> {dst}");
}
