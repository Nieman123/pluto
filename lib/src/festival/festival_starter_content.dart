import '../../manafest_content.dart';
import 'festival_models.dart';

/// Starting copy carried over from Manafest 2026 so 2027 can be edited
/// rather than written from scratch. Imported as unpublished drafts, with
/// venue details set for Avalon in Westminster, SC.
class FestivalStarterSection {
  const FestivalStarterSection({
    required this.category,
    required this.title,
    required this.body,
  });

  final FestivalInfoCategory category;
  final String title;
  final String body;

  Map<String, dynamic> toFirestore(int sortOrder) => <String, dynamic>{
    'title': title,
    'body': body,
    'category': category.name,
    'holdersOnly': false,
    'isPublished': false,
    'sortOrder': sortOrder,
  };
}

const List<FestivalStarterSection> manaFest2026StarterSections =
    <FestivalStarterSection>[
      FestivalStarterSection(
        category: FestivalInfoCategory.essentials,
        title: 'Event Info',
        body: 'From Thursday night to Sunday morning, we are taking over Avalon in Westminster, SC.\n\nRaw energy, heavy bass, and regional DJs are at the center of the weekend. Two stages run all weekend: the Main Stage, powered by BASSBOSS speakers for deep, high-impact sound, and the Grove Stage.\n\nBring your crew, set up camp, and lock in for a full weekend of underground sound.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.essentials,
        title: 'Gate Times',
        body: 'Thursday Early Arrival: 2–9 PM. You may arrive as soon as gates open at 2 PM, and a Thursday Early Arrival pass is required. Friday and Saturday: 10 AM–9 PM. Entry ends when gates close for the night. You may leave and re-enter during the day while gates are open.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.essentials,
        title: 'Check-in',
        body: 'Bring a valid government-issued photo ID. ManaFest is a 21+ event. Festival tickets are digital, so have yours ready on your phone at check-in. Car camping passes are also digital, and one pass is required per vehicle. You will receive your wristband at check-in.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.gettingThere,
        title: 'Directions',
        body: 'Navigate to Avalon in Westminster, South Carolina (https://maps.app.goo.gl/j1baeKYewSDAtVh38). Use Google Maps for the most reliable routing and traffic updates. After turning in at the venue, follow event staff signs for parking and check-in.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.camping,
        title: 'Camping',
        body: 'Camp only in designated areas. Car camping pass is a separate pass. One pass is required per vehicle. No generators, please. No glass. Pack for changing weather, including rain. Bring reusable water containers, personal lighting, and basic campsite gear.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.rules,
        title: 'Festival Rules',
        body: 'No weapons. No pets. No campfires or grills. Personal sound systems are allowed, but please be mindful of neighboring campsites and keep the volume respectful. Follow staff instructions and venue boundaries. Keep camps and shared spaces clean, and pack out what you pack in.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.principles,
        title: 'Be the vibe you want to see in the world.',
        body: 'Successful manifestation requires participation! Dress up, dress down, just dress yourself, as yourself. Bring it all out, except for the phones, put those away as much as you can.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.principles,
        title: 'Leave no trace.',
        body: 'Please help us keep this beautiful place clean, so events can continue to happen here. Clean up after yourselves, and support each other by cleaning up an extra piece. It only takes a small amount of awareness and effort from everyone, to leave the land the way we found it.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.principles,
        title: 'If you see something, say something.',
        body: 'If you see someone acting strangely, by themselves, or toward another, find one of our volunteers, or find any of the festival staff.',
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.principles,
        title: 'Consent: A foundational potion ingredient for any successful festival brew.',
        body: "A lot of us are strangers to each other, or friends of friends. Please be cordial and respectful of each other's space and autonomy. We want everyone to feel safe.\n\nKind words, and asking before touching, is essential for everyone to have a good time.",
      ),
      FestivalStarterSection(
        category: FestivalInfoCategory.principles,
        title: 'Be self-reliant!',
        body: 'Bring everything you need to party. The only things for purchase at the festival are from the food and art vendors.',
      ),
    ];

/// Turns the "What else can I do" groups from the website copy into
/// "Things to do" sections, one per group.
List<FestivalStarterSection> experienceStarterSections(
  ManaFestExperience experience,
) {
  return <FestivalStarterSection>[
    for (final ManaFestExperienceGroup group in experience.groups)
      FestivalStarterSection(
        category: FestivalInfoCategory.experiences,
        title: group.title,
        body: group.items
            .map(
              (ManaFestExperienceItem item) => item.hasLink
                  ? '\u2022 ${item.text} ${item.linkText} (${item.url})'
                  : '\u2022 ${item.text}',
            )
            .join('\n'),
      ),
  ];
}
