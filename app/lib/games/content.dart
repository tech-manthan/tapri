/// Prompts and word lists for Tapri's games. Everything here is written for
/// strangers: no personal questions, nothing sexual, nothing that asks
/// someone where they live or how to reach them.
library;

class QuizQuestion {
  final String q;
  final List<String> options;
  final int answer;
  const QuizQuestion(this.q, this.options, this.answer);
}

const quizQuestions = <QuizQuestion>[
  QuizQuestion('What is the capital of India?', ['New Delhi', 'Mumbai', 'Kolkata', 'Chennai'], 0),
  QuizQuestion("What is India's national animal?", ['Tiger', 'Lion', 'Elephant', 'Leopard'], 0),
  QuizQuestion("What is India's national bird?", ['Peacock', 'Parrot', 'Sparrow', 'Eagle'], 0),
  QuizQuestion('Which river flows through Varanasi?', ['Ganga', 'Yamuna', 'Godavari', 'Narmada'], 0),
  QuizQuestion('How many states does India have?', ['26', '28', '29', '30'], 1),
  QuizQuestion('Who wrote "Jana Gana Mana"?', ['Rabindranath Tagore', 'Bankim Chandra Chattopadhyay', 'Sarojini Naidu', 'Subramania Bharati'], 0),
  QuizQuestion('Who wrote "Vande Mataram"?', ['Bankim Chandra Chattopadhyay', 'Rabindranath Tagore', 'Muhammad Iqbal', 'Jawaharlal Nehru'], 0),
  QuizQuestion('In which city is the Taj Mahal?', ['Agra', 'Delhi', 'Lucknow', 'Jaipur'], 0),
  QuizQuestion('Which emperor built the Taj Mahal?', ['Shah Jahan', 'Akbar', 'Babur', 'Aurangzeb'], 0),
  QuizQuestion('Who was the first Prime Minister of India?', ['Jawaharlal Nehru', 'Sardar Patel', 'Lal Bahadur Shastri', 'Indira Gandhi'], 0),
  QuizQuestion('Who was the first President of India?', ['Rajendra Prasad', 'S. Radhakrishnan', 'Zakir Husain', 'V. V. Giri'], 0),
  QuizQuestion('In which year did India become independent?', ['1945', '1947', '1950', '1942'], 1),
  QuizQuestion('On which date is Republic Day?', ['15 August', '26 January', '2 October', '14 November'], 1),
  QuizQuestion('Which is the largest Indian state by area?', ['Rajasthan', 'Madhya Pradesh', 'Maharashtra', 'Uttar Pradesh'], 0),
  QuizQuestion('Which is the smallest Indian state by area?', ['Goa', 'Sikkim', 'Tripura', 'Mizoram'], 0),
  QuizQuestion('Which state is called the land of five rivers?', ['Punjab', 'Haryana', 'Bihar', 'Assam'], 0),
  QuizQuestion('Kathakali is a dance from which state?', ['Kerala', 'Odisha', 'Manipur', 'Gujarat'], 0),
  QuizQuestion('Bihu is celebrated mainly in which state?', ['Assam', 'Bihar', 'Punjab', 'Karnataka'], 0),
  QuizQuestion('In which city is the Golden Temple?', ['Amritsar', 'Chandigarh', 'Ludhiana', 'Patiala'], 0),
  QuizQuestion('In which city is the Hawa Mahal?', ['Jaipur', 'Udaipur', 'Jodhpur', 'Bikaner'], 0),
  QuizQuestion('In which city is the Gateway of India?', ['Mumbai', 'Kolkata', 'Chennai', 'Kochi'], 0),
  QuizQuestion('In which city is the Charminar?', ['Hyderabad', 'Bengaluru', 'Bhopal', 'Lucknow'], 0),
  QuizQuestion('In which city is the Victoria Memorial?', ['Kolkata', 'Mumbai', 'Delhi', 'Shimla'], 0),
  QuizQuestion('Who is known as the Missile Man of India?', ['A. P. J. Abdul Kalam', 'Vikram Sarabhai', 'Homi Bhabha', 'C. V. Raman'], 0),
  QuizQuestion("What was ISRO's first mission to Mars called?", ['Mangalyaan', 'Chandrayaan', 'Gaganyaan', 'Aditya'], 0),
  QuizQuestion('Chandrayaan-3 landed near which part of the Moon?', ['South pole', 'North pole', 'Equator', 'Far side'], 0),
  QuizQuestion("What was the name of India's first satellite?", ['Aryabhata', 'Bhaskara', 'Rohini', 'INSAT-1A'], 0),
  QuizQuestion('In which year did India first win the Cricket World Cup?', ['1983', '1987', '2007', '2011'], 0),
  QuizQuestion('Who captained India to the 1983 World Cup win?', ['Kapil Dev', 'Sunil Gavaskar', 'Mohinder Amarnath', 'Ravi Shastri'], 0),
  QuizQuestion('Which cricketer is called the "God of Cricket"?', ['Sachin Tendulkar', 'MS Dhoni', 'Virat Kohli', 'Rahul Dravid'], 0),
  QuizQuestion('Which sport is Dhyan Chand famous for?', ['Hockey', 'Football', 'Wrestling', 'Athletics'], 0),
  QuizQuestion('Neeraj Chopra won Olympic gold in which event?', ['Javelin throw', 'Shot put', 'High jump', '100 metres'], 0),
  QuizQuestion('Who was the first Indian woman to win an Olympic medal?', ['Karnam Malleswari', 'P. T. Usha', 'Mary Kom', 'Saina Nehwal'], 0),
  QuizQuestion('Which Mughal emperor founded Fatehpur Sikri?', ['Akbar', 'Humayun', 'Jahangir', 'Shah Jahan'], 0),
  QuizQuestion('In which year was the Dandi March?', ['1930', '1919', '1942', '1920'], 0),
  QuizQuestion('Who is called the Father of the Nation in India?', ['Mahatma Gandhi', 'Jawaharlal Nehru', 'B. R. Ambedkar', 'Subhas Chandra Bose'], 0),
  QuizQuestion('In which language was the Panchatantra first written?', ['Sanskrit', 'Pali', 'Tamil', 'Prakrit'], 0),
  QuizQuestion("Who was India's first chess grandmaster?", ['Viswanathan Anand', 'Pentala Harikrishna', 'Koneru Humpy', 'D. Gukesh'], 0),
  QuizQuestion('In which city is the Lotus Temple?', ['New Delhi', 'Pune', 'Ahmedabad', 'Patna'], 0),
  QuizQuestion('In which state is the Konark Sun Temple?', ['Odisha', 'West Bengal', 'Andhra Pradesh', 'Bihar'], 0),
  QuizQuestion('In which state are the Ajanta caves?', ['Maharashtra', 'Madhya Pradesh', 'Karnataka', 'Gujarat'], 0),
  QuizQuestion('The Sundarbans are best known for what kind of forest?', ['Mangrove', 'Pine', 'Desert scrub', 'Bamboo'], 0),
  QuizQuestion('Which ocean lies to the south of India?', ['Indian Ocean', 'Pacific Ocean', 'Atlantic Ocean', 'Arctic Ocean'], 0),
  QuizQuestion('Which planet is called the Red Planet?', ['Mars', 'Venus', 'Jupiter', 'Mercury'], 0),
  QuizQuestion('How many players does a cricket team have on the field?', ['9', '10', '11', '12'], 2),
  QuizQuestion('Which city is called the Silicon Valley of India?', ['Bengaluru', 'Hyderabad', 'Pune', 'Chennai'], 0),
  QuizQuestion('Which city is known as the Pink City?', ['Jaipur', 'Udaipur', 'Mysuru', 'Indore'], 0),
  QuizQuestion('Thiruvananthapuram is the capital of which state?', ['Kerala', 'Tamil Nadu', 'Karnataka', 'Goa'], 0),
  QuizQuestion('Bharatanatyam comes from which state?', ['Tamil Nadu', 'Kerala', 'Odisha', 'Uttar Pradesh'], 0),
  QuizQuestion('Who wrote the Sanskrit Ramayana?', ['Valmiki', 'Tulsidas', 'Kalidasa', 'Ved Vyasa'], 0),
  QuizQuestion('Who is traditionally said to have written the Mahabharata?', ['Ved Vyasa', 'Valmiki', 'Kalidasa', 'Chanakya'], 0),
  QuizQuestion('Which is the largest planet in our solar system?', ['Jupiter', 'Saturn', 'Neptune', 'Earth'], 0),
  QuizQuestion('Mumbai is the capital of which state?', ['Maharashtra', 'Gujarat', 'Goa', 'Karnataka'], 0),
  QuizQuestion('Which festival is known as the festival of lights?', ['Diwali', 'Holi', 'Onam', 'Pongal'], 0),
  QuizQuestion('Onam is celebrated mainly in which state?', ['Kerala', 'Tamil Nadu', 'Assam', 'Rajasthan'], 0),
];

class EmojiClue {
  final String clue;
  final List<String> answers;
  const EmojiClue(this.clue, this.answers);
}

const emojiMovies = <EmojiClue>[
  EmojiClue('🦁👑', ['The Lion King', 'Lion King']),
  EmojiClue('🚢🧊💔', ['Titanic']),
  EmojiClue('👨‍👧‍👧🤼‍♀️🥇', ['Dangal']),
  EmojiClue('3️⃣🎓🤪', ['3 Idiots', 'Three Idiots']),
  EmojiClue('🚂🌻💑', ['Dilwale Dulhania Le Jayenge', 'DDLJ']),
  EmojiClue('👽📻🌍', ['PK']),
  EmojiClue('🦖🏝️', ['Jurassic Park']),
  EmojiClue('❄️👸⛄', ['Frozen']),
  EmojiClue('🐠🔍', ['Finding Nemo']),
  EmojiClue('🏹👑⚔️🏰', ['Baahubali', 'Bahubali']),
  EmojiClue('🚀🌽🕳️', ['Interstellar']),
  EmojiClue('👻🚫', ['Ghostbusters']),
  EmojiClue('🧙‍♂️💍🌋', ['The Lord of the Rings', 'Lord of the Rings']),
  EmojiClue('🐼🥋', ['Kung Fu Panda']),
  EmojiClue('🍫🏭', ['Charlie and the Chocolate Factory']),
  EmojiClue('🧒🏠🎄😱', ['Home Alone']),
  EmojiClue('🐀👨‍🍳', ['Ratatouille']),
  EmojiClue('🎈🏠👴', ['Up']),
  EmojiClue('🤖🌱', ['WALL-E', 'Wall E']),
  EmojiClue('🧞‍♂️🪔', ['Aladdin']),
  EmojiClue('🏏🤠🌾', ['Lagaan']),
  EmojiClue('🐎🔫🪙', ['Sholay']),
  EmojiClue('🚀🔴👩‍🔬', ['Mission Mangal']),
  EmojiClue('👨‍👩‍👦‍👦😄😢', ['Kabhi Khushi Kabhie Gham', 'K3G']),
  EmojiClue('👨‍⚕️🤵🤗', ['Munna Bhai MBBS', 'Munnabhai MBBS']),
  EmojiClue('🏃‍♂️🇮🇳🥇', ['Bhaag Milkha Bhaag']),
  EmojiClue('🐻🐍🧒🌴', ['The Jungle Book', 'Jungle Book']),
  EmojiClue('🦈🏊', ['Jaws']),
  EmojiClue('🏴‍☠️🚢💀', ['Pirates of the Caribbean']),
  EmojiClue('🕰️🚗⚡', ['Back to the Future']),
  EmojiClue('🏹🔥👧', ['The Hunger Games', 'Hunger Games']),
  EmojiClue('👸🐸', ['The Princess and the Frog', 'Princess and the Frog']),
  EmojiClue('🧑‍🚀🌕', ['Apollo 13', 'First Man']),
  EmojiClue('🏏🏆8️⃣3️⃣', ['83']),
  EmojiClue('🐒🐒🐒👑', ['Planet of the Apes']),
];

class HangmanWord {
  final String category;
  final String word;
  const HangmanWord(this.category, this.word);
}

const _hangmanByCategory = {
  'Fruit': ['mango', 'banana', 'guava', 'papaya', 'pomegranate', 'watermelon', 'pineapple', 'jackfruit', 'coconut', 'lychee'],
  'Animal': ['elephant', 'tiger', 'peacock', 'camel', 'leopard', 'rhinoceros', 'crocodile', 'kangaroo', 'giraffe', 'dolphin'],
  'Food': ['samosa', 'biryani', 'dosa', 'idli', 'jalebi', 'paneer', 'pakora', 'khichdi', 'chapati', 'rasgulla'],
  'Place': ['kerala', 'goa', 'mumbai', 'jaipur', 'shimla', 'ladakh', 'varanasi', 'mysuru', 'darjeeling', 'kolkata'],
  'Sport': ['cricket', 'football', 'badminton', 'kabaddi', 'hockey', 'tennis', 'chess', 'wrestling', 'archery', 'boxing'],
  'Thing': ['umbrella', 'kite', 'lantern', 'guitar', 'bicycle', 'scooter', 'teapot', 'notebook', 'rangoli', 'candle'],
};

final hangmanWords = <HangmanWord>[
  for (final e in _hangmanByCategory.entries)
    for (final w in e.value) HangmanWord(e.key, w),
];

const drawingWords = [
  'tree', 'house', 'sun', 'moon', 'star', 'fish', 'cat', 'dog', 'car', 'bus', 'train', 'boat', 'kite', 'umbrella', 'chair', //
  'table', 'cup', 'bat', 'ball', 'flower', 'apple', 'banana', 'mango', 'elephant', 'peacock', 'camel', 'snake', 'ladder', //
  'rainbow', 'cloud', 'rain', 'mountain', 'river', 'bridge', 'rocket', 'airplane', 'phone', 'laptop', 'guitar', 'drum', //
  'book', 'pencil', 'clock', 'glasses', 'hat', 'shoe', 'sock', 'key', 'lock', 'door', 'window', 'candle', 'cake', 'pizza', //
  'samosa', 'balloon', 'gift', 'crown', 'heart', 'butterfly', 'bee', 'spider', 'turtle', 'rabbit', 'horse', 'cow', //
  'rickshaw', 'scooter', 'bicycle', 'helicopter', 'tent', 'lighthouse', 'castle', 'robot', 'ghost', 'snowman', //
  'volcano', 'cactus', 'mushroom', 'anchor', 'ice cream', 'football', 'dinosaur', 'pumpkin', 'whale', 'owl',
];

const wouldYouRather = <(String, String)>[
  ('Unlimited chai', 'Unlimited coffee'),
  ('Live in the mountains', 'Live by the beach'),
  ('Be able to fly', 'Be invisible'),
  ('Only street food forever', 'Only home food forever'),
  ('Only Bollywood movies', 'Only Hollywood movies'),
  ('Travel to the past', 'Travel to the future'),
  ('Never use social media again', 'Never watch a movie again'),
  ('A pet tiger', 'A pet elephant'),
  ('Speak every language', 'Play every instrument'),
  ('Always 10 minutes early', 'Always 10 minutes late'),
  ('Win a cricket World Cup', 'Win an Olympic gold'),
  ('Live without music', 'Live without movies'),
  ('Read minds', 'See the future'),
  ('Be a famous singer', 'Be a famous actor'),
  ('Summer all year', 'Monsoon all year'),
  ('Only sweet food', 'Only spicy food'),
  ('Explore space', 'Explore the deep ocean'),
  ('Lose your phone', 'Lose your wallet'),
  ('A personal chef', 'A personal driver'),
  ('The funniest in the room', 'The smartest in the room'),
  ('A big city', 'A small village'),
  ('A road trip across India', 'A train journey across India'),
  ('Never need sleep', 'Never need food'),
  ('Cook anything', 'Fix anything'),
  ('Free Wi-Fi everywhere', 'Free food everywhere'),
  ('Meet your favourite cricketer', 'Meet your favourite actor'),
  ('Sing instead of talking', 'Dance instead of walking'),
  ('An hour stuck in traffic', '15 minutes stuck in a lift'),
  ('A time machine', 'A teleporter'),
  ('No sweets for a year', 'No fried food for a year'),
  ('Be a superhero', 'Be a wizard'),
  ('Win the lottery', 'Find your dream job'),
  ('Talk to animals', 'Talk to plants'),
  ('Watch a match in the stadium', 'Watch it at home with friends'),
  ('Visit Ladakh next', 'Visit Kerala next'),
  ('Have a garden', 'Have a swimming pool'),
];

/// Places for Atlas (say a place that starts with the last letter of the
/// one before). Stored in lower case; matching ignores spaces and dots.
const atlasPlaces = [
  // Countries
  'afghanistan', 'albania', 'algeria', 'argentina', 'armenia', 'australia', 'austria', 'azerbaijan', 'bahrain',
  'bangladesh', 'belarus', 'belgium', 'bhutan', 'bolivia', 'botswana', 'brazil', 'bulgaria', 'cambodia', 'cameroon',
  'canada', 'chad', 'chile', 'china', 'colombia', 'croatia', 'cuba', 'cyprus', 'denmark', 'djibouti', 'ecuador', 'egypt',
  'estonia', 'ethiopia', 'fiji', 'finland', 'france', 'gabon', 'georgia', 'germany', 'ghana', 'greece', 'guatemala',
  'guyana', 'haiti', 'honduras', 'hungary', 'iceland', 'india', 'indonesia', 'iran', 'iraq', 'ireland', 'israel', 'italy',
  'jamaica', 'japan', 'jordan', 'kazakhstan', 'kenya', 'kuwait', 'laos', 'latvia', 'lebanon', 'libya', 'lithuania',
  'luxembourg', 'madagascar', 'malaysia', 'maldives', 'mali', 'malta', 'mauritius', 'mexico', 'mongolia', 'morocco',
  'mozambique', 'myanmar', 'namibia', 'nepal', 'netherlands', 'new zealand', 'nicaragua', 'niger', 'nigeria', 'norway',
  'oman', 'pakistan', 'panama', 'paraguay', 'peru', 'philippines', 'poland', 'portugal', 'qatar', 'romania', 'russia',
  'rwanda', 'saudi arabia', 'senegal', 'serbia', 'singapore', 'slovakia', 'slovenia', 'somalia', 'south africa',
  'south korea', 'spain', 'sri lanka', 'sudan', 'sweden', 'switzerland', 'syria', 'taiwan', 'tajikistan', 'tanzania',
  'thailand', 'togo', 'tunisia', 'turkey', 'uganda', 'ukraine', 'united kingdom', 'united states', 'uruguay',
  'uzbekistan', 'venezuela', 'vietnam', 'yemen', 'zambia', 'zimbabwe',
  // Indian cities and states
  'agra', 'ahmedabad', 'aizawl', 'ajmer', 'allahabad', 'amritsar', 'aurangabad', 'bengaluru', 'bhopal', 'bhubaneswar',
  'bikaner', 'chandigarh', 'chennai', 'coimbatore', 'cuttack', 'darjeeling', 'dehradun', 'delhi', 'dhanbad', 'gangtok',
  'gaya', 'goa', 'gurugram', 'guwahati', 'gwalior', 'hyderabad', 'imphal', 'indore', 'itanagar', 'jabalpur', 'jaipur',
  'jaisalmer', 'jalandhar', 'jammu', 'jamshedpur', 'jodhpur', 'kanpur', 'kochi', 'kohima', 'kolkata', 'kota',
  'kozhikode', 'lucknow', 'ludhiana', 'madurai', 'mangaluru', 'meerut', 'mumbai', 'mysuru', 'nagpur', 'nashik',
  'noida', 'ooty', 'patna', 'puducherry', 'pune', 'puri', 'raipur', 'rajkot', 'ranchi', 'rishikesh', 'shillong',
  'shimla', 'srinagar', 'surat', 'thane', 'thiruvananthapuram', 'tirupati', 'udaipur', 'ujjain', 'vadodara',
  'varanasi', 'vijayawada', 'visakhapatnam', 'warangal', 'assam', 'bihar', 'gujarat', 'haryana', 'karnataka', 'kerala',
  'ladakh', 'manipur', 'meghalaya', 'mizoram', 'nagaland', 'odisha', 'punjab', 'rajasthan', 'sikkim', 'tamil nadu',
  'telangana', 'tripura', 'uttarakhand',
  // World cities
  'amsterdam', 'athens', 'bangkok', 'barcelona', 'beijing', 'berlin', 'boston', 'brussels', 'cairo', 'cape town',
  'chicago', 'colombo', 'dhaka', 'doha', 'dubai', 'dublin', 'edinburgh', 'geneva', 'hanoi', 'hong kong', 'istanbul',
  'jakarta', 'kabul', 'karachi', 'kathmandu', 'kyoto', 'lagos', 'lima', 'lisbon', 'london', 'los angeles', 'madrid',
  'manila', 'melbourne', 'milan', 'moscow', 'munich', 'nairobi', 'osaka', 'oslo', 'ottawa', 'paris', 'prague', 'rome',
  'seoul', 'shanghai', 'sydney', 'tehran', 'tokyo', 'toronto', 'vancouver', 'venice', 'vienna', 'warsaw', 'yangon',
  'zurich',
];

/// Letters that plenty of places (and songs) start with, for the opening letter.
const goodStartLetters = 'abcdgjklmnprst';
