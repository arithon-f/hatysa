namespace MooHeadless.Bridge;

/// System.Random tal como lo implementa el Mono de Unity 5.2 (mcs/class/corlib/System/Random.cs, Mono 2.x).
/// El de .NET (Net5CompatSeedImpl, heredado de .NET Framework) usa inextp = 21 y Next() devuelve el entero interno;
/// Mono usa inextp = 31 y Next() = (int)(Sample() * int.MaxValue). Con la misma semilla las secuencias no se parecen,
/// así que la galaxia generada no era la del juego original (y caía en datos de mods que el original nunca tocaba).
/// UnityPatcher reemplaza cada «new System.Random(...)» de Assembly-CSharp por esta clase.
public class MonoRandom : Random
{
    private const int MBIG = int.MaxValue;
    private const int MSEED = 161803398;

    private int _inext, _inextp;
    private readonly int[] _seedArray = new int[56];

    public MonoRandom() : this(Environment.TickCount) { }

    public MonoRandom(int seed) : base(0)
    {
        int ii, mj, mk;
        mj = seed == int.MinValue ? MSEED - Math.Abs(int.MinValue + 1) : MSEED - Math.Abs(seed);
        _seedArray[55] = mj;
        mk = 1;
        for (int i = 1; i < 55; i++)
        {
            ii = (21 * i) % 55;
            _seedArray[ii] = mk;
            mk = mj - mk;
            if (mk < 0) mk += MBIG;
            mj = _seedArray[ii];
        }
        for (int k = 1; k < 5; k++)
        {
            for (int i = 1; i < 56; i++)
            {
                _seedArray[i] -= _seedArray[1 + (i + 30) % 55];
                if (_seedArray[i] < 0) _seedArray[i] += MBIG;
            }
        }
        _inext = 0;
        _inextp = 31;
    }

    protected override double Sample()
    {
        if (++_inext >= 56) _inext = 1;
        if (++_inextp >= 56) _inextp = 1;
        int retVal = _seedArray[_inext] - _seedArray[_inextp];
        if (retVal < 0) retVal += MBIG;
        _seedArray[_inext] = retVal;
        return retVal * (1.0 / MBIG);
    }

    public override int Next() => (int)(Sample() * int.MaxValue);

    public override int Next(int maxValue)
    {
        if (maxValue < 0) throw new ArgumentOutOfRangeException(nameof(maxValue));
        return (int)(Sample() * maxValue);
    }

    public override int Next(int minValue, int maxValue)
    {
        if (minValue > maxValue) throw new ArgumentOutOfRangeException(nameof(minValue));
        uint diff = (uint)(maxValue - minValue);
        if (diff <= 1) return minValue;
        return (int)((uint)(Sample() * diff) + minValue);
    }

    public override void NextBytes(byte[] buffer)
    {
        for (int i = 0; i < buffer.Length; i++) buffer[i] = (byte)(Sample() * (byte.MaxValue + 1));
    }

    public override double NextDouble() => Sample();
}
