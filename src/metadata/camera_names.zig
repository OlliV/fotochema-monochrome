//! Makers of cameras and their models, to suggest in the metadata window. Not
//! complete, and any other text can be typed there.

const std = @import("std");

/// Names from before and after mergers are makers of their own, as the camera says.
pub const makers = [_][:0]const u8{
    "Adams & Co.",
    "Adox",
    "Agfa",
    "Agfa-Ansco",
    "Agfa-Gevaert",
    "Aires",
    "Alpa",
    "Alsaphot",
    "Altissa",
    "Ansco",
    "Anthony",
    "Anthony & Scovill",
    "APeM",
    "Arca-Swiss",
    "Argus",
    "Arsenal",
    "Asahi Pentax",
    "Balda",
    "Barnet Ensign",
    "Beier",
    "Belca",
    "Bellieni",
    "BelOMO",
    "Bencini",
    "Bilora",
    "Blair",
    "Bolsey",
    "Braun",
    "Bronica",
    "Burke & James",
    "Busch",
    "Butcher",
    "Calumet",
    "Cambo",
    "Canham",
    "Canon",
    "Century",
    "Certo",
    "Chamonix",
    "Chinon",
    "Chiyoda Kogaku",
    "Ciro",
    "Closter",
    "Conley",
    "Contax",
    "Contessa",
    "Contessa-Nettel",
    "Corfield",
    "Coronet",
    "Cosina",
    "Dacora",
    "De Vere",
    "Deardorff",
    "Demaria-Lapierre",
    "Detrola",
    "Diax",
    "Drexler & Nagel",
    "Ducati",
    "Eastman Kodak",
    "Ebony",
    "Edixa",
    "Eho-Altissa",
    "Ensign",
    "Ernemann",
    "Exakta",
    "FED",
    "Ferrania",
    "Finetta",
    "Foca",
    "Folmer & Schwing",
    "Folmer Graflex",
    "Franka",
    "Franke & Heidecke",
    "Fujica",
    "Fujifilm",
    "Futura",
    "GAF",
    "Gallus",
    "Gamma",
    "Gandolfi",
    "Gaumont",
    "Gibellini",
    "Goerz",
    "GOMZ",
    "Gowland",
    "Graflex",
    "Gundlach",
    "Hasselblad",
    "Holga",
    "Horseman",
    "Houghton",
    "Houghton-Butcher",
    "Hüttig",
    "Ica",
    "Ihagee",
    "Ikeda",
    "Ilford",
    "Iloca",
    "Intrepid",
    "Jules Richard",
    "Kamera-Werk Tharandt",
    "Kamera-Werke Niedersedlitz",
    "Kamera-Werkstätten (KW)",
    "Kershaw",
    "Kiev",
    "KMZ",
    "Kodak",
    "Kodak AG",
    "Konica",
    "Konica Minolta",
    "Konishiroku",
    "Krauss",
    "Krügener",
    "Kuribayashi",
    "Kyocera",
    "Lancaster",
    "Leica",
    "Leidolf",
    "Leitz",
    "Leotax",
    "Linhof",
    "Lizars",
    "LOMO",
    "Lomography",
    "Lotus",
    "Lumière",
    "Mackenstein",
    "Mamiya",
    "Marion",
    "Mentor",
    "Meopta",
    "Minolta",
    "Minox",
    "Miranda",
    "MOM",
    "MPP",
    "Murer & Duroni",
    "Musashino",
    "Nagaoka",
    "Nagel",
    "Nettel",
    "Newman & Guardia",
    "Nicca",
    "Nikon",
    "Nippon Kogaku",
    "Officine Galileo",
    "Olympus",
    "Omega",
    "Optikotechna",
    "Palmos",
    "Pentacon",
    "Pentax",
    "Petri",
    "Phillips",
    "Photavit",
    "Plaubel",
    "Polaroid",
    "Pouva",
    "Praktica",
    "Purma",
    "Rectaflex",
    "Regula",
    "Reid",
    "Richter",
    "Ricoh",
    "Rietzschel",
    "Riken",
    "Robot",
    "Rochester Optical",
    "Rollei",
    "Rolleiflex",
    "Ross",
    "Ross-Ensign",
    "Royer",
    "Sanderson",
    "Scovill",
    "SEM",
    "Seneca",
    "Shen-Hao",
    "Shew",
    "Sinar",
    "Stegemann",
    "Steinheil",
    "Tachihara",
    "Thornton-Pickard",
    "Tokyo Kogaku",
    "Topcon",
    "Toyo",
    "Universal",
    "VEB Zeiss Ikon",
    "Voigtländer",
    "Vredeborch",
    "Walker",
    "Welta",
    "Wirgin",
    "Wisner",
    "Wista",
    "Wray",
    "Wünsche",
    "WZFO",
    "Yashica",
    "Zeiss Ikon",
    "Zeiss Ikon Voigtländer",
    "Zenit",
    "Zenza Bronica",
    "Zone VI",
    "Zorki",
    "Zulauf",
    "Zunow",
};

pub const Models = struct { []const u8, []const []const u8 };

/// A model sold under several names is with each of them.
pub const models = [_]Models{
    .{ "Adox", &.{
        "Golf", "Polo", "Sport", "300",
    } },
    .{ "Agfa", &.{
        "Ambi Silette", "Billy Record", "Isola",   "Isolette I", "Isolette II",    "Isolette III", "Karat",
        "Optima",       "Record III",   "Silette", "Standard",   "Super Isolette",
    } },
    .{ "Agfa-Ansco", &.{
        "Universal View", "Commercial View",
    } },
    .{ "Alpa", &.{
        "Alpa 6c", "Alpa 9d", "Alpa 10d", "Alpa 11e", "Alpa Reflex", "12 SWA", "12 TC", "12 WA",
    } },
    .{ "Altissa", &.{
        "Altiflex", "Altissa Box", "Altix",
    } },
    .{ "Ansco", &.{
        "Commercial View", "Universal View", "Speedex", "Super Speedex",
    } },
    .{ "Anthony", &.{
        "Champion", "Climax", "Novel", "Phantom",
    } },
    .{ "Arca-Swiss", &.{
        "Basic", "F-Classic", "F-Line", "F-Metric", "M-Monolith", "Oschwald", "Reflex", "Rm3d", "Rm2d",
    } },
    .{ "Argus", &.{
        "A", "C3", "C4",
    } },
    .{ "Asahi Pentax", &.{
        "Asahiflex", "ES", "K", "S1a", "S3", "SV", "Spotmatic", "6x7",
    } },
    .{ "Balda", &.{
        "Baldalux", "Baldax", "Baldina", "Baldixette", "Super Baldax", "Super Baldina",
    } },
    .{ "Belca", &.{
        "Belfoca", "Beltica",
    } },
    .{ "Bronica", &.{
        "C", "D", "EC", "ETRS", "ETRSi", "GS-1", "RF645", "S", "S2A", "SQ-A", "SQ-Ai",
    } },
    .{ "Burke & James", &.{
        "Grover", "Orbit", "Press", "Rembrandt Portrait", "Speed Press", "Watson Press",
    } },
    .{ "Busch", &.{
        "Pressman C", "Pressman D",
    } },
    .{ "Calumet", &.{
        "C-1", "CC-400", "CC-401", "CC-402", "Cadet", "45N", "45NX", "Wood Field XM",
    } },
    .{ "Cambo", &.{
        "Legend", "Master", "SC", "SCII", "Ultima 45", "Wide 650", "Wide DS", "Wide RS",
    } },
    .{ "Canham", &.{
        "DLC45", "JMC 8x10", "MQC57", "Standard 8x10",
    } },
    .{ "Canon", &.{
        "7", "A-1", "AE-1", "Canonet QL17 GIII", "F-1", "FTb", "II", "IIIA", "IVSB", "P", "EOS-1V",
    } },
    .{ "Century", &.{
        "Century View", "Grand", "Studio", "No. 7 Studio",
    } },
    .{ "Certo", &.{
        "Certo Six", "Certosport", "Dolly", "Dollina", "Super Sport Dolly",
    } },
    .{ "Chamonix", &.{
        "045F1", "045F2", "045H1", "045N-1", "045N-2", "057N", "810V", "Alpinist X",
    } },
    .{ "Conley", &.{
        "Kewaunee", "View",
    } },
    .{ "Contax", &.{
        "I", "II", "III", "IIa", "IIIa", "S", "RTS", "139 Quartz", "T", "T2", "G1", "G2", "645",
    } },
    .{ "Contessa", &.{
        "Alino", "Nettix",
    } },
    .{ "Contessa-Nettel", &.{
        "Adoro",  "Argus",  "Citoskop",     "Cocarette", "Deckrullo", "Duchessa", "Ergo", "Onito", "Piccolette",
        "Sonnet", "Tessco", "Tropen Adoro",
    } },
    .{ "Corfield", &.{
        "Periflex", "Periflex 3",
    } },
    .{ "De Vere", &.{
        "Devon", "Monorail 5x4",
    } },
    .{ "Deardorff", &.{
        "V4", "V5", "V8", "V11", "Baby Deardorff", "Commercial", "Special", "Triamapro",
    } },
    .{ "Demaria-Lapierre", &.{
        "Dehel", "Jumelle Capsa", "Telka III",
    } },
    .{ "Eastman Kodak", &.{
        "Cirkut", "Commercial View", "Empire State", "Kodak 2D", "Master View", "View Camera No. 2",
    } },
    .{ "Ebony", &.{
        "23S",  "45S", "45SU", "45SW", "RSW45", "RW45", "SLW45", "SV45TE", "SV45U", "SV57", "SV810", "SW23",
        "SW45",
    } },
    .{ "Edixa", &.{
        "Edixa Reflex", "Edixa-Mat", "Prismaflex",
    } },
    .{ "Ensign", &.{
        "Autorange 820", "Carbine",    "Commando",     "Ful-Vue", "Midget", "Reflex", "Roll Film Reflex",
        "Selfix 420",    "Selfix 820", "Selfix 16-20",
    } },
    .{ "Ernemann", &.{
        "Bobette", "Bob",            "Ermanox",      "Ermanox Reflex", "Globus", "Heag", "Klapp", "Liliput", "Miniatur Klapp",
        "Mignon",  "Simplex Reflex", "Tropen Klapp", "Unette",
    } },
    .{ "Exakta", &.{
        "Kine Exakta", "VP Exakta", "Varex", "Varex IIa", "Varex VX", "VX1000", "Exakta 66", "Exa", "Exa II",
        "RTL1000",
    } },
    .{ "FED", &.{
        "1", "2", "3", "4", "5",
    } },
    .{ "Foca", &.{
        "PF1", "PF2B", "PF3", "Universel",
    } },
    .{ "Folmer & Schwing", &.{
        "Banquet", "Cirkut No. 10", "Cycle Graphic", "Sky Scraper", "Graflex",
    } },
    .{ "Folmer Graflex", &.{
        "Graflex Series B", "Graflex Series D", "Pacemaker Speed Graphic", "Anniversary Speed Graphic",
    } },
    .{ "Franka", &.{
        "Rolfix", "Solida",
    } },
    .{ "Franke & Heidecke", &.{
        "Heidoscop", "Rolleidoscop", "Rolleiflex", "Rolleicord",
    } },
    .{ "Fujifilm", &.{
        "G617", "GA645", "GF670", "GS645", "GSW690", "GW670", "GW690", "GX617", "GX680",
    } },
    .{ "Gandolfi", &.{
        "Imperial", "Precision", "Universal", "Traditional", "Variant",
    } },
    .{ "Gaumont", &.{
        "Block-Notes", "Spido",
    } },
    .{ "Gibellini", &.{
        "ACN45", "GP810", "Bellatrix",
    } },
    .{ "Goerz", &.{
        "Anschütz",
        "Ango",
        "Folding Reflex",
        "Roll-Tengor",
        "Tenax",
        "Tengor",
        "Vest Pocket Tenax",
    } },
    .{ "Gowland", &.{
        "Pocket View", "Gowlandflex",
    } },
    .{ "Graflex", &.{
        "Auto Graflex",   "Anniversary Speed Graphic", "Century Graphic",         "Compact Graflex",          "Crown Graphic",
        "Graphic View",   "Graphic View II",           "Miniature Speed Graphic", "National Graflex",         "Naturalists' Graflex",
        "Norita",         "Pacemaker Crown Graphic",   "Pacemaker Speed Graphic", "Press Graflex",            "RB Auto Graflex",
        "RB Super D",     "RB Series B",               "RB Series C",             "RB Series D",              "Speed Graphic",
        "Stereo Graphic", "Super Graphic",             "Super Speed Graphic",     "Top Handle Speed Graphic", "XL",
    } },
    .{ "Gundlach", &.{
        "Korona",      "Korona Banquet", "Korona Home Portrait", "Korona Panoramic View", "Korona Pictorial View",
        "Korona View",
    } },
    .{ "Hasselblad", &.{
        "1000F",              "1600F", "500C",    "500C/M", "500EL",  "500EL/M", "501C",     "501C/M", "503CW", "503CX", "2000FC",
        "201F",               "203FE", "205TCC",  "903SWC", "905SWC", "ArcBody", "FlexBody", "H1",     "SWA",   "SWC",   "SWC/M",
        "Supreme Wide Angle", "XPan",  "XPan II",
    } },
    .{ "Holga", &.{
        "120N", "120GN", "135",
    } },
    .{ "Horseman", &.{
        "45FA", "45HD",  "45HF", "45LE", "45LX", "450", "612", "617", "760", "970", "980", "985", "L45", "L57",
        "L810", "SW612", "VH",   "VH-R",
    } },
    .{ "Houghton", &.{
        "Klito", "Sanderson", "Ticka", "Triple Victo",
    } },
    .{ "Hüttig", &.{
        "Atom", "Ideal", "Lloyd", "Stereolette",
    } },
    .{ "Ica", &.{
        "Atom",     "Bebe",   "Cupido",  "Icarette", "Ideal",        "Juwel",           "Lloyd",   "Maximar", "Minimum Palmos", "Nixe",
        "Polyscop", "Sirene", "Tropica", "Trona",    "Tudor Reflex", "Universal Juwel", "Victrix",
    } },
    .{ "Ihagee", &.{
        "Duplex",    "Exa",                   "Kine Exakta", "Night Exakta", "Paff", "Patent Klappreflex", "Parvola", "Ultrix",
        "VP Exakta", "Zweiverschluss Duplex",
    } },
    .{ "Ikeda", &.{
        "Anba",
    } },
    .{ "Ilford", &.{
        "Advocate", "Sportsman", "Witness", "Titan",
    } },
    .{ "Intrepid", &.{
        "4x5", "5x7", "8x10",
    } },
    .{ "Jules Richard", &.{
        "Glyphoscope",
        "Homéos",
        "Vérascope",
    } },
    .{ "Kamera-Werk Tharandt", &.{
        "Reflekta II", "Weltaflex",
    } },
    .{ "Kamera-Werkstätten (KW)", &.{
        "Patent Etui", "Pilot 6", "Pilot Reflex", "Pilot Super", "Praktiflex", "Praktica", "Praktina",
    } },
    .{ "Kiev", &.{
        "4", "4A", "6C", "60", "88", "10", "15",
    } },
    .{ "Kodak", &.{
        "Autographic Kodak Special", "Bantam Special", "Brownie",            "Cirkut",     "Ektra",              "Kodak 2D",
        "Master View",               "Medalist",       "Medalist II",        "Monitor",    "No. 1 Pocket Kodak", "No. 3A Folding Pocket Kodak",
        "Retina I",                  "Retina II",      "Retina IIa",         "Retina IIc", "Retina IIIc",        "Retina IIIC",
        "Retina Reflex",             "Retinette",      "Super Kodak Six-20", "Tourist",    "Vest Pocket Kodak",  "View Camera No. 2",
    } },
    .{ "Konica", &.{
        "Autoreflex T", "Hexar AF", "Hexar RF", "I", "II", "III", "IIIA",
    } },
    .{ "Krauss", &.{
        "Eka", "Peggy", "Takyr",
    } },
    .{ "Lancaster", &.{
        "Instantograph", "Le Merveilleux", "Watch Camera",
    } },
    .{ "Leica", &.{
        "I",    "Standard", "II", "III", "IIIa",   "IIIb",     "IIIc", "IIId",         "IIIf", "IIIg", "M1",        "M2",           "M3", "M4",
        "M4-2", "M4-P",     "M5", "M6",  "M6 TTL", "M7",       "MP",   "M-A",          "CL",   "CM",   "Leicaflex", "Leicaflex SL", "R3", "R4",
        "R5",   "R6",       "R7", "R8",  "R9",     "0-Series", "72",   "250 Reporter",
    } },
    .{ "Leidolf", &.{
        "Leidox", "Lordomat", "Lordox",
    } },
    .{ "Linhof", &.{
        "Aero Technika",           "Color",            "Kardan Bi",          "Kardan Color",   "Kardan GT",          "Kardan GTL",           "Kardan Master GTL",
        "Kardan RE",               "Kardan Standard",  "Kardan Super Color", "M679",           "Master Technika",    "Master Technika 2000", "Master Technika 3000",
        "Master Technika Classic", "Precision",        "Press 70",           "Standard Press", "Super Technika III", "Super Technika IV",    "Super Technika V",
        "Technar",                 "Technika",         "Technika I",         "Technika II",    "Technika III",       "Technika 70",          "Technikardan 23S",
        "Technikardan 45",         "Technikardan 45S", "Technorama 612",     "Technorama 617", "Technorama 617S",    "Technorama 617S III",
    } },
    .{ "Lizars", &.{
        "Challenge",
    } },
    .{ "LOMO", &.{
        "LC-A", "Lubitel 2", "Lubitel 166", "Smena 8M",
    } },
    .{ "Lomography", &.{
        "Diana F+", "LC-A+", "LC-Wide", "Belair X 6-12", "Lubitel 166+",
    } },
    .{ "Lotus", &.{
        "Rapid Field", "View",
    } },
    .{ "Mackenstein", &.{
        "Francia", "Jumelle",
    } },
    .{ "Mamiya", &.{
        "6",              "7",         "7II",  "C22",        "C33",         "C220", "C330",        "M645", "645 Super", "645 Pro TL", "Press",
        "Press Super 23", "Universal", "RB67", "RB67 Pro S", "RB67 Pro SD", "RZ67", "RZ67 Pro II",
    } },
    .{ "Marion", &.{
        "Soho Reflex", "Soho Tropical Reflex",
    } },
    .{ "Mentor", &.{
        "Compur Reflex", "Klappreflex", "Mentorett", "Panorama", "Reflex", "Studio", "Dreivier",
    } },
    .{ "Meopta", &.{
        "Flexaret", "Flexaret VI", "Flexaret VII", "Magnola", "Magnola 13x18", "Mikroma", "Opema",
    } },
    .{ "Minolta", &.{
        "Autocord", "CLE", "Maxxum 7000", "SR-1", "SR-7", "SR-T 101", "X-700", "XD-7", "XE-1", "XK",
    } },
    .{ "Minox", &.{
        "Riga", "A", "B", "C", "LX", "35 EL", "35 GT",
    } },
    .{ "Miranda", &.{
        "Sensorex", "T",
    } },
    .{ "MPP", &.{
        "Micro-Technical Mark VI", "Micro-Technical Mark VII", "Micro-Technical Mark VIII", "Micro-Press",
        "Monorail",                "Microcord",                "Microflex",
    } },
    .{ "Musashino", &.{
        "Rittreck IIa", "Rittreck View", "Optika IIa",
    } },
    .{ "Nagaoka", &.{
        "4x5", "5x7", "8x10",
    } },
    .{ "Nagel", &.{
        "Pupille", "Ranca", "Recomar 18", "Recomar 33", "Vollenda",
    } },
    .{ "Nettel", &.{
        "Deckrullo", "Sonnet", "Tropen Deckrullo",
    } },
    .{ "Newman & Guardia", &.{
        "Baby Sibyl", "New Special Sibyl", "Nydia", "Reflex", "Sibyl", "Special B", "Trellis",
    } },
    .{ "Nikon", &.{
        "I",  "M",   "S",    "S2",           "S3",            "S4",        "SP", "F", "F2", "F3", "F4", "F5", "F6", "F100", "FA", "FE", "FE2",
        "FM", "FM2", "FM3A", "Nikkormat FT", "Nikkormat FTn", "Nikonos V",
    } },
    .{ "Olympus", &.{
        "35 RC", "35 SP",  "M-1", "OM-1", "OM-2", "OM-3", "OM-4", "OM-4 Ti", "Pen", "Pen F", "Pen FT", "XA",
        "mju",   "mju II",
    } },
    .{ "Omega", &.{
        "45D", "45E", "45F", "View 45",
    } },
    .{ "Palmos", &.{
        "Minimum Palmos", "Stereo Palmos",
    } },
    .{ "Pentacon", &.{
        "Pentacon F", "Pentacon Six", "Pentacon Six TL", "Penti",
    } },
    .{ "Pentax", &.{
        "6x7", "67", "67II", "645", "645N", "K1000", "KX", "LX", "ME Super", "MX",
    } },
    .{ "Phillips", &.{
        "Compact II", "Explorer", "Advantage",
    } },
    .{ "Plaubel", &.{
        "Aufnahme",       "Makina",            "Makina II",          "Makina IIa", "Makina IIS",    "Makina III",      "Makina IIIR",
        "Makina 67",      "Makina W67",        "Makinette",          "Makiflex",   "Peco Junior",   "Peco Profia",     "Peco Supra",
        "Peco Universal", "Peco Universal II", "Peco Universal III", "Roll-Op",    "Stereo Makina", "Brooks Veriwide", "69W Proshift",
    } },
    .{ "Polaroid", &.{
        "110A", "110B", "195", "600SE", "MP-4", "SX-70",
    } },
    .{ "Praktica", &.{
        "FX", "FX2", "IV", "V", "VF", "LTL", "L", "MTL 3", "MTL 5", "Nova", "B200", "Praktisix",
    } },
    .{ "Reid", &.{
        "I", "III",
    } },
    .{ "Richter", &.{
        "Reflecta",
    } },
    .{ "Ricoh", &.{
        "500 GX", "Diacord", "GR1", "GR1s", "GR1v", "GR21", "Ricohflex",
    } },
    .{ "Rietzschel", &.{
        "Clack", "Heli-Clack", "Linear-Clack", "Kosmo-Clack", "Miniatur-Clack",
    } },
    .{ "Robot", &.{
        "I", "II", "IIa", "Royal 24", "Royal 36", "Star",
    } },
    .{ "Rochester Optical", &.{
        "Carlton", "Empire State", "King Poco", "Monitor", "Pony Premo", "Poco", "Premo", "Universal", "View",
    } },
    .{ "Rollei", &.{
        "35",              "35 S", "35 T", "35 SE", "35 TE", "Rolleiflex SL35", "Rolleiflex SL66", "Rolleiflex 6006",
        "Rolleiflex 6008",
    } },
    .{ "Rolleiflex", &.{
        "Original", "Standard", "Automat", "Baby 4x4", "T",    "2.8A", "2.8B", "2.8C", "2.8D", "2.8E", "2.8F",
        "2.8GX",    "2.8FX",    "3.5B",    "3.5C",     "3.5E", "3.5F", "Tele", "Wide", "SL35", "SL66", "SLX",
        "6006",     "6008",
    } },
    .{ "Sanderson", &.{
        "Regular", "De Luxe", "Junior", "Tropical",
    } },
    .{ "SEM", &.{
        "Semflex", "Semflex Standard", "Semflex Studio",
    } },
    .{ "Seneca", &.{
        "Black Beauty", "Camera City View", "Competitor View", "Improved View", "New Improved View",
    } },
    .{ "Shen-Hao", &.{
        "HZX45-IIA", "HZX57-IIA", "PTB45", "PTB57", "PTB810", "TZ45-IIB", "TFC45", "TFC617", "XPO45",
    } },
    .{ "Shew", &.{
        "Eclipse", "Xit",
    } },
    .{ "Sinar", &.{
        "Norma", "F",    "F1",     "F2",    "P", "P2", "P3", "P SE", "E", "E2", "X", "C", "C2", "S", "A1", "Alpina",
        "Handy", "Zoom", "Expert", "arTec",
    } },
    .{ "Stegemann", &.{
        "Studio", "Reise", "Field",
    } },
    .{ "Tachihara", &.{
        "Fiel Stand 45", "Fiel Stand 57", "Fiel Stand 810", "Hope",
    } },
    .{ "Thornton-Pickard", &.{
        "Amber",       "College",         "Duchess", "Imperial", "Junior Special Ruby Reflex", "Ruby", "Royal Ruby",
        "Ruby Reflex", "Triple Imperial", "Victory",
    } },
    .{ "Topcon", &.{
        "Horseman 970", "RE Super", "Super D",
    } },
    .{ "Toyo", &.{
        "23G",  "45A",  "45AII", "45AR",   "45AX",  "45C",   "45CF", "45CX", "45D", "45E", "45F", "45G", "45GII",
        "45GX", "810G", "810M",  "810MII", "VX125", "VX23D",
    } },
    .{ "VEB Zeiss Ikon", &.{
        "Contax D", "Contax E", "Contax F", "Contax S", "Ercona", "Pentacon", "Taxona", "Tenax",
    } },
    .{ "Voigtländer", &.{
        "Alpin",           "Avus",          "Bergheil", "Bessa",     "Bessa I",   "Bessa II",  "Bessa 46",  "Bessa 66",      "Bessa RF",
        "Bessa L",         "Bessa R",       "Bessa R2", "Bessa R2A", "Bessa R3A", "Bessa R4A", "Bessa III", "Bessamatic",    "Bijou",
        "Brillant",        "Heliar Reflex", "Inos",     "Perkeo",    "Perkeo I",  "Perkeo II", "Prominent", "Prominent 6x9", "Superb",
        "Tropen Bergheil", "Ultramatic",    "Vag",      "Virtus",    "Vitessa",   "Vito",      "Vito B",    "Vito II",       "Vitomatic",
    } },
    .{ "Walker", &.{
        "Titan SF", "Titan XL",
    } },
    .{ "Welta", &.{
        "Belmira",     "Garant", "Gucki",      "Peerless", "Penti", "Perfekta", "Perle",     "Radial",    "Reflekta",
        "Reflekta II", "Solida", "Superfekta", "Symbol",   "Trio",  "Watson",   "Welta 6x9", "Weltaflex", "Weltax",
        "Welti",       "Weltix", "Weltini",    "Weltur",
    } },
    .{ "Wirgin", &.{
        "Edixa Reflex", "Gewirette", "Auta",
    } },
    .{ "Wisner", &.{
        "Expedition", "Flight", "Pocket Expedition", "Technical Field", "Traditional",
    } },
    .{ "Wista", &.{
        "45D", "45DX", "45N", "45RF", "45SP", "45VX", "M450", "Field 45", "Field 810",
    } },
    .{ "Wünsche", &.{
        "Afpi", "Mars", "Reicka",
    } },
    .{ "Yashica", &.{
        "635", "Electro 35", "Mat", "Mat-124", "Mat-124 G", "T4", "T5",
    } },
    .{ "Zeiss Ikon", &.{
        "Adoro",            "Baby Ikonta",    "Bob",            "Box-Tengor",     "Cocarette",        "Contaflex",       "Contaflex TLR", "Contarex",
        "Contax",           "Contax I",       "Contax II",      "Contax III",     "Contax IIa",       "Contax IIIa",     "Contessa",      "Contina",
        "Deckrullo-Nettel", "Donata",         "Ermanox",        "Favorit",        "Icarette",         "Ideal",           "Ikoflex",       "Ikonta",
        "Juwel",            "Kolibri",        "Kosmopolit",     "Lloyd",          "Maximar",          "Mess-Ikonta",     "Miroflex",      "Miroflex A",
        "Miroflex B",       "Nettar",         "Nettax",         "Nettel",         "Nixe",             "Orix",            "Piccolette",    "Simplex",
        "Sirene",           "Super Ikonta A", "Super Ikonta B", "Super Ikonta C", "Super Ikonta III", "Super Ikonta IV", "Super Nettel",  "Symbolica",
        "Taxona",           "Tenax I",        "Tenax II",       "Trona",          "Tropen Adoro",     "Universal Juwel", "Volta",
    } },
    .{ "Zeiss Ikon Voigtländer", &.{
        "Bessamatic", "Icarex 35", "Icarex 35 S", "Ultramatic", "Vitessa",
    } },
    .{ "Zenit", &.{
        "3M", "11", "12", "122", "B", "E", "EM", "ET", "TTL",
    } },
    .{ "Zenza Bronica", &.{
        "C", "D", "EC", "ETR", "ETRS", "GS-1", "S", "S2", "S2A", "SQ",
    } },
    .{ "Zone VI", &.{
        "4x5", "8x10",
    } },
    .{ "Zorki", &.{
        "1", "3", "3M", "4", "4K", "5", "6", "10",
    } },
};

/// Of one maker, or none if it isn't known.
pub fn of(maker: []const u8) []const []const u8 {
    for (models) |m| if (std.ascii.eqlIgnoreCase(m[0], maker)) return m[1];
    return &.{};
}

/// With the maker in front, unless the model has it already.
pub fn fullName(arena: std.mem.Allocator, maker: []const u8, model: []const u8) ![:0]const u8 {
    if (std.mem.startsWith(u8, model, maker)) return arena.dupeSentinel(u8, model, 0);
    return std.fmt.allocPrintSentinel(arena, "{s} {s}", .{ maker, model }, 0);
}

test "models are of known makers and fit their field" {
    for (models, 0..) |m, i| {
        for (makers) |maker| {
            if (std.mem.eql(u8, maker, m[0])) break;
        } else return error.UnknownMaker;
        for (models[0..i]) |before| try std.testing.expect(!std.mem.eql(u8, before[0], m[0]));
        for (m[1], 0..) |model, k| {
            try std.testing.expect(m[0].len + 1 + model.len <= 64);
            for (m[1][0..k]) |before| try std.testing.expect(!std.mem.eql(u8, before, model));
        }
    }
    try std.testing.expectEqualStrings("Norma", of("sinar")[0]);
    try std.testing.expectEqual(@as(usize, 0), of("Nobody").len);
}

test "the maker is said once" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("Sinar Norma", try fullName(arena.allocator(), "Sinar", "Norma"));
    try std.testing.expectEqualStrings("Pentacon Six", try fullName(arena.allocator(), "Pentacon", "Pentacon Six"));
}
