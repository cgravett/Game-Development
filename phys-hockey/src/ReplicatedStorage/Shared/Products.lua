--!strict
-- Build 43: the Robux developer products for single shop items (Server StoreService grants them;
-- the shop's Robux button shows only for items listed here). Each product's price on Roblox is
-- Catalog.robuxPrice(item): Build 45, the coin price at the 10,000-coin pack's rate (199 Robux for
-- 10,000 coins), rounded to the nearest Robux. Regional pricing is off on every product, so the price
-- the button shows is the price charged.
--
-- The Mystery Box and the coin packs are in GameConfig (Box.ProductId, CoinPacks). The season
-- pass is a game pass (SeasonPass premiumPassId): it's bought whole, never item by item.
--
-- Never change or reuse an id once it's live: receipts in flight are matched to it.

local Products = {}

-- item id -> developer product id (created with Open Cloud, 29 Nov 2026; the list with names and
-- icons is games/robo-hockey/assets/products/PRODUCT_IDS.md).
Products.Items = {
	-- PRODUCTS_START
	-- Headwear
	beanie = 3737593317,
	cap = 3737593327,
	party = 3737593335,
	tophat = 3737593354,
	viking = 3737593367,
	melon = 3737593384,
	crown = 3737593404,
	propeller = 3737593427,
	trapper = 3737593444,
	antlers = 3737593462,
	cometcrown = 3737593557,
	stormcloud = 3737593571,
	ringedplanet = 3737593579,
	ufohat = 3737593588,
	durag = 3737629122, -- Build 45
	-- Hair
	spiky = 3737593603,
	long = 3737593614,
	mohawk = 3737593624,
	afro = 3737593632,
	bun = 3737593642,
	pigtails = 3737593656,
	bob = 3737593676,
	quiff = 3737593689,
	ponytail = 3737593698,
	curly = 3737593712,
	firespikes = 3737593720,
	starpuff = 3737593726,
	waves = 3737629109, -- Build 45
	-- Face
	shades = 3737593734,
	glasses = 3737593746,
	mustache = 3737593749,
	rednose = 3737593756,
	beard = 3737593807,
	eyepatch = 3737593822,
	goggles = 3737593830,
	monocle = 3737593839,
	bandage = 3737593847,
	starshades = 3737593862,
	cyberscanner = 3737593868,
	hypnospecs = 3737593902,
	pixelshades = 3737593920,
	-- Sticks
	baguette = 3737593939,
	curlingbroom = 3737593953,
	bamboo = 3737593972,
	vikingoar = 3737593986,
	thunderbolt = 3737594002,
	banana = 3737594030,
	hotdog = 3737594044,
	icepop = 3737594054,
	fairwayclub = 3737594064,
	rockaxe = 3737594077,
	-- Back bling
	puckpack = 3737594087,
	mininet = 3737594101,
	shredboard = 3737594129,
	penguinpal = 3737594144,
	champcup = 3737594157,
	snowpal = 3737594169,
	resurfacer = 3737594183,
	cocoamug = 3737594196,
	skatepair = 3737594213,
	miniscoreboard = 3737594254,
	-- Goal sounds
	duckyhorn = 3737594270,
	goathorn = 3737594288,
	partyhorn = 3737594356,
	vikinghorn = 3737594371,
	trainhorn = 3737594385,
	-- Rinks
	moonrink = 3737594399,
	candyrink = 3737594415,
	beachrink = 3737594424,
	volcanorink = 3737594435,
	neonrink = 3737594447,
	-- Outfits (Build 48)
	tracksuit = 3737872258,
	hoodie = 3737872274,
	flannel = 3737872281,
	refstripes = 3737872306,
	spacesuit = 3737872316,
	piratecoat = 3737872324,
	knightarmor = 3737872341,
	shadowninja = 3737872349,
	moltencore = 3737872358,
	discofever = 3737872381,
	-- PRODUCTS_END
} :: { [string]: number }

-- product id -> item id (worked out once).
Products.ItemByProduct = {} :: { [number]: string }
for itemId, productId in Products.Items do
	Products.ItemByProduct[productId] = itemId
end

return Products
