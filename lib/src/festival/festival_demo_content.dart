import 'dart:ui' show Color;

import 'festival_models.dart';
import 'festival_repository.dart';

/// Staging-only demo content for Manafest 2027: the 2026 poster lineup on two
/// stages, with a made-up Thursday night to Sunday morning schedule at Avalon.
/// Lets the hub be tested end to end before the real schedule exists.

/// Older copy named the 2026 venue; these become the 2027 venue.
const Map<String, String> avalonReplacements = <String, String>{
  'Three Creeks Campground in Anderson, South Carolina':
      'Avalon in Westminster, South Carolina',
  'Three Creeks Campground in Anderson, SC': 'Avalon in Westminster, SC',
  'Three Creeks Campground': 'Avalon',
  'Three Creeks Camp': 'Avalon',
  'Three Creeks': 'Avalon',
  'Anderson, South Carolina': 'Westminster, South Carolina',
  'Anderson, SC': 'Westminster, SC',
  'For two nights in September': 'From Thursday night to Sunday morning',
  'the campground area': 'the venue',
};

String toAvalon(String text) {
  String out = text;
  avalonReplacements.forEach((String from, String to) {
    out = out.replaceAll(from, to);
  });
  return out;
}

const String avalonDirectionsUrl =
    'https://maps.app.goo.gl/j1baeKYewSDAtVh38';

/// The 2026 poster lineup, headliners first.
const List<String> manaFestDemoLineup = <String>[
  'Citron',
  'In Plain Sight',
  'Just Nieman',
  'Divine Thud',
  'Mind Goblin',
  'Powl',
  'Malfunction',
  'Brandon Manitoba',
  'XplorR',
  'Tato',
  'Grandma Pam',
  'Audionista',
  'Cur8',
  'Brizzero',
  'Diamond Child',
  'The Mixstress',
  'Jon Searcy',
  'Shady Lion',
  'Kandilion',
  'Salusa',
  'Astro Tempus',
  'Urs Truly',
  'Enki',
  'L-Mattrix',
  'Moh Steez',
  'Lantern',
  'Jonsey',
  'Beat Rabbit',
];

class DemoStage {
  const DemoStage(this.name, this.color);
  final String name;
  final int color;
}

const List<DemoStage> manaFestDemoStages = <DemoStage>[
  DemoStage('Main Stage', 0xFFFFB45C),
  DemoStage('Grove Stage', 0xFF7FD1B9),
];

/// One set. [day] 0 is Thursday; times past midnight use the next day.
class DemoSet {
  const DemoSet(
    this.stage,
    this.day,
    this.start,
    this.minutes, {
    this.artists = const <String>[],
    this.title,
    this.notes = '',
  });

  final int stage;
  final int day;

  /// 24-hour clock, e.g. 2230.
  final int start;
  final int minutes;
  final List<String> artists;
  final String? title;
  final String notes;
}

const List<DemoSet> manaFestDemoSchedule = <DemoSet>[
  // Thursday: opening night.
  DemoSet(0, 0, 2000, 60, artists: <String>['Jonsey']),
  DemoSet(0, 0, 2100, 60, artists: <String>['Kandilion']),
  DemoSet(0, 0, 2200, 75, artists: <String>['Grandma Pam']),
  DemoSet(0, 0, 2315, 90, artists: <String>['Divine Thud']),
  DemoSet(1, 0, 2100, 60, artists: <String>['Beat Rabbit']),
  DemoSet(1, 0, 2200, 60, artists: <String>['Moh Steez']),
  DemoSet(1, 0, 2300, 90, artists: <String>['Astro Tempus']),
  // Friday.
  DemoSet(1, 1, 1100, 60, title: 'Morning yoga', notes: 'Bring a mat.'),
  DemoSet(0, 1, 1600, 60, artists: <String>['Salusa']),
  DemoSet(0, 1, 1700, 60, artists: <String>['Brizzero']),
  DemoSet(0, 1, 1800, 75, artists: <String>['Diamond Child']),
  DemoSet(0, 1, 1915, 75, artists: <String>['Cur8']),
  DemoSet(0, 1, 2030, 75, artists: <String>['Malfunction']),
  DemoSet(0, 1, 2145, 75, artists: <String>['Mind Goblin']),
  DemoSet(0, 1, 2300, 90, artists: <String>['Just Nieman']),
  DemoSet(0, 2, 0030, 120, artists: <String>['In Plain Sight']),
  DemoSet(1, 1, 1800, 60, artists: <String>['L-Mattrix']),
  DemoSet(1, 1, 1900, 60, artists: <String>['Shady Lion']),
  DemoSet(1, 1, 2000, 60, artists: <String>['Enki']),
  DemoSet(1, 1, 2100, 30, title: 'Fire flow by Pyro.Possum'),
  DemoSet(1, 1, 2130, 90, artists: <String>['Audionista']),
  DemoSet(1, 1, 2300, 90, artists: <String>['Tato']),
  DemoSet(1, 2, 0030, 90, artists: <String>['The Mixstress']),
  // Saturday.
  DemoSet(1, 2, 1100, 60, title: 'Morning yoga', notes: 'Bring a mat.'),
  DemoSet(1, 2, 1230, 60, title: 'Sound bath'),
  DemoSet(0, 2, 1600, 60, artists: <String>['Urs Truly']),
  DemoSet(0, 2, 1700, 75, artists: <String>['Jon Searcy']),
  DemoSet(0, 2, 1815, 75, artists: <String>['XplorR']),
  DemoSet(0, 2, 1930, 75, artists: <String>['Brandon Manitoba']),
  DemoSet(0, 2, 2045, 75, artists: <String>['Powl']),
  DemoSet(0, 2, 2200, 30, title: 'Fire flow by Pyro.Possum'),
  DemoSet(0, 2, 2230, 120, artists: <String>['Citron']),
  DemoSet(
    0,
    3,
    0030,
    150,
    artists: <String>['Just Nieman', 'Divine Thud'],
    title: 'Closing B2B: Just Nieman x Divine Thud',
  ),
  DemoSet(1, 2, 1800, 90, artists: <String>['Lantern']),
  DemoSet(1, 2, 1930, 90, artists: <String>['Astro Tempus']),
  DemoSet(1, 2, 2100, 90, artists: <String>['Moh Steez']),
  DemoSet(1, 2, 2230, 90, artists: <String>['Grandma Pam']),
  DemoSet(1, 3, 0000, 120, artists: <String>['The Mixstress']),
  // Sunday morning.
  DemoSet(1, 3, 0800, 60, title: 'Sunrise sound bath'),
];

/// The Thursday on or before [start], at midnight local time.
DateTime demoThursday(DateTime start) {
  final DateTime day = DateTime(start.year, start.month, start.day);
  final int back = (day.weekday - DateTime.thursday) % 7;
  return day.subtract(Duration(days: back));
}

DateTime demoSetStart(DateTime thursday, DemoSet set) => DateTime(
  thursday.year,
  thursday.month,
  thursday.day + set.day,
  set.start ~/ 100,
  set.start % 100,
);

/// Demo pins laid out to match the placeholder map art: the paths from the
/// gate lead to the main stage, the grove stage, camping and parking.
class DemoPin {
  const DemoPin(this.title, this.type, this.x, this.y, this.description);
  final String title;
  final FestivalPinType type;
  final double x;
  final double y;
  final String description;
}

const List<DemoPin> manaFestDemoPins = <DemoPin>[
  DemoPin('Main Stage', FestivalPinType.stage, .5, .38,
      'The big room under the lights. Headliners every night.'),
  DemoPin('Grove Stage', FestivalPinType.stage, .78, .6,
      'Tucked in the trees by the creek. Deeper cuts and sunrise sets.'),
  DemoPin('Main gate', FestivalPinType.entrance, .5, .93,
      'Wristbands, ticket scans and re-entry.'),
  DemoPin('Info and lost and found', FestivalPinType.info, .58, .84,
      'Questions, lost items and volunteer check-in.'),
  DemoPin('Camping', FestivalPinType.camping, .2, .4,
      'Tent camping. Quiet zone toward the back tree line.'),
  DemoPin('Parking', FestivalPinType.parking, .24, .86,
      'One car per ticket. Follow the volunteers.'),
  DemoPin('Water refill', FestivalPinType.water, .66, .28,
      'Free filtered water. Bring your own bottle.'),
  DemoPin('Bathrooms', FestivalPinType.bathrooms, .34, .6,
      'Flush trailers and showers.'),
  DemoPin('Medical', FestivalPinType.medical, .42, .74,
      'Staffed all weekend. Come by for anything, no judgment.'),
  DemoPin('Bahn Gul', FestivalPinType.food, .62, .52,
      'Food all weekend, late-night menu after midnight.'),
  DemoPin('Kandi Coven', FestivalPinType.vendors, .36, .48,
      'Kandi, art and festival goods.'),
  DemoPin('Fire flow circle', FestivalPinType.art, .68, .72,
      'Flow arts and fire spinning after dark.'),
];

/// Loads the demo stages, lineup and schedule (published), switches info
/// copy to Avalon and publishes it. Safe to run twice: existing stages,
/// artists and sets with the same name or title and start are reused.
Future<String> loadManaFestDemoContent(
  FestivalRepository repository,
  Festival festival,
) async {
  final DateTime? start = festival.startAt;
  if (start == null) {
    throw StateError('Set the festival start date first.');
  }
  final DateTime thursday = demoThursday(start.toLocal());
  final String id = festival.id;

  final Map<String, String> stageIds = <String, String>{
    for (final FestivalStage s in await repository.watchStages(id).first)
      s.name.toLowerCase(): s.id,
  };
  for (int i = 0; i < manaFestDemoStages.length; i++) {
    final DemoStage stage = manaFestDemoStages[i];
    stageIds[stage.name.toLowerCase()] ??= await repository.saveContent(
      id,
      'stages',
      null,
      <String, dynamic>{
        'name': stage.name,
        'color': festivalColorHex(Color(stage.color)),
        'sortOrder': i * 10,
      },
    );
  }

  final Map<String, String> artistIds = <String, String>{
    for (final FestivalArtist a
        in await repository.watchArtists(id, includeDrafts: true).first)
      a.name.toLowerCase(): a.id,
  };
  int newArtists = 0;
  for (int i = 0; i < manaFestDemoLineup.length; i++) {
    final String name = manaFestDemoLineup[i];
    final String? existing = artistIds[name.toLowerCase()];
    artistIds[name.toLowerCase()] = await repository.saveContent(
      id,
      'artists',
      existing,
      <String, dynamic>{
        'name': name,
        'isPublished': true,
        'sortOrder': i * 10,
        if (existing == null) ...<String, dynamic>{
          'genres': '',
          'bio': '',
          'imageUrl': '',
          'links': <dynamic>[],
        },
      },
    );
    if (existing == null) newArtists++;
  }

  final Set<String> existingSets = <String>{
    for (final FestivalSet s
        in await repository.watchSets(id, includeDrafts: true).first)
      '${s.title}|${s.startAt?.millisecondsSinceEpoch}',
  };
  int newSets = 0;
  for (final DemoSet set in manaFestDemoSchedule) {
    final DateTime startAt = demoSetStart(thursday, set);
    final String title = set.title ?? set.artists.join(' b2b ');
    if (existingSets.contains('$title|${startAt.millisecondsSinceEpoch}')) {
      continue;
    }
    await repository.saveContent(id, 'sets', null, <String, dynamic>{
      'title': title,
      'artistIds': <String>[
        for (final String a in set.artists) artistIds[a.toLowerCase()]!,
      ],
      'stageId': stageIds[manaFestDemoStages[set.stage].name.toLowerCase()],
      'startAt': startAt,
      'endAt': startAt.add(Duration(minutes: set.minutes)),
      'notes': set.notes,
      'isPublished': true,
    });
    newSets++;
  }

  int infoUpdated = 0;
  for (final FestivalInfoSection section
      in await repository
          .watchInfo(id, access: FestivalAccessLevel.admin)
          .first) {
    await repository.saveContent(id, 'info', section.id, <String, dynamic>{
      'title': toAvalon(section.title),
      'body': toAvalon(section.body),
      'isPublished': true,
    });
    infoUpdated++;
  }

  final Set<String> existingPins = <String>{
    for (final FestivalMapPin p
        in await repository.watchMapPins(id, includeDrafts: true).first)
      p.title.toLowerCase(),
  };
  int newPins = 0;
  for (int i = 0; i < manaFestDemoPins.length; i++) {
    final DemoPin pin = manaFestDemoPins[i];
    if (existingPins.contains(pin.title.toLowerCase())) continue;
    await repository.saveContent(id, 'mapPins', null, <String, dynamic>{
      'title': pin.title,
      'type': pin.type.name,
      'x': pin.x,
      'y': pin.y,
      'description': pin.description,
      'isPublished': true,
      'sortOrder': i * 10,
    });
    newPins++;
  }
  if (festival.directionsUrl.isEmpty) {
    await repository.saveFestival(id, <String, dynamic>{
      'directionsUrl': avalonDirectionsUrl,
    });
  }
  await repository.saveFeature(
    id,
    FestivalFeature.map,
    const FestivalFeatureSettings(published: true, holdersOnly: false),
  );

  return 'Loaded 2 stages, $newArtists new artists, $newSets sets, '
      '$newPins map pins, and switched $infoUpdated info sections to Avalon '
      '(all published).';
}
