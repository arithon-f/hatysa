import Foundation

extension MooGlossary {
    /// Texto del juego (Localization/Frontend/Tooltips.csv y las descripciones de cada estructura o avance), sin cifras que un mod pueda cambiar.
    /// Clave: comienzo de la fila en inglés.
    static let terms: [(key: String, text: String)] = [
        // Créditos
        ("Taxes", "Paid by the population of your colonies. You set the rate in Empire. Any increase causes a drop in morale."),
        ("Trade Goods", "A colony project that converts part of its production into credits."),
        ("Resources", "You can trade them with other races, and ships whose parts use a resource you own cost less to build."),
        ("Structure Upkeep", "Credits paid each turn to maintain the structures of your colonies."),
        ("Developments Upkeep", "Credits paid each turn to maintain structures built by your Space Factories."),
        ("Leaders Upkeep", "The salaries of your leaders."),
        ("Blockade Losses", "Credits confiscated by the hostile fleets that blockade your colonies."),
        // Puntos de mando
        ("Leader Bonus", "Bonuses from your leaders' skills."),
        ("Subspace Communications", "More command points from every Star Base, Battle Station and Star Fortress. Only your best communications technology counts."),
        ("Space Factory", "Builds structures in space. It must stay in place until the structure is finished or progress is halted."),
        ("Military Outpost", "A base that guards a warp point and joins every battle fought there."),
        // Investigación
        ("Heightened Intelligence", "Genetic engineering that increases the research output of all scientists."),
        // Colonia
        ("Morale", "The percentage of the population willing to work. When it drops, the dissatisfied part stops working."),
        ("Pollution", "The result of industrial waste. Each biome withstands a certain level before degrading. Pollution also reduces food production."),
        ("Blockade", "A hostile fleet orbits the colony unchallenged, lowering morale, confiscating credits, and blocking buyouts. Break it with your fleet, an ally's, or planetary defenses."),
        ("Unassimilated", "Conquered population at half output until it assimilates."),
    ]
}
