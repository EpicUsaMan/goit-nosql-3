# MovieLens 1M on Neo4j

Query files: `part2_load.cypher`, `queries/part3.cypher`,
`queries/part4_supernodes.cypher`, `queries/part5_gds.cypher`. All queries
ran against a live Neo4j 5.18 instance (APOC 5.18.0, GDS 2.6.9). Every
number below is real output.

## Setup

1. Copy `.env.example` to `.env` (defaults work as-is).
2. Start Neo4j: `docker-compose up -d` (Neo4j 5.18 with APOC and GDS
   plugins).
3. Install dependencies: `pip install -r requirements.txt`
4. Download the dataset: `python download_data.py` (needs Kaggle
   credentials, saves to `data/`).
5. Convert to CSV: `python convert.py` (writes UTF-8 CSV files into
   `import/`, which the container mounts as its Neo4j import folder).
6. Load nodes and edges: run `part2_load.cypher` in Neo4j Browser or
   `cypher-shell`.
7. Run the query files in order: `queries/part3.cypher` ->
   `queries/part4_supernodes.cypher` -> `queries/part5_gds.cypher`

`.env`, `data/`, `import/` are gitignored. Screenshots of query results are
in `screenshots/`.

---

## Part 1. Graph schema

```
+--------------------+       RATED           +--------------------+     HAS_GENRE     +----------------+
|       :User        |---------------------->|       :Movie       |------------------>|     :Genre     |
|--------------------|  rating:    int 1..5  |--------------------|  (no properties)  |----------------|
| userId     int  PK |  timestamp: int       | movieId    int  PK |                   | name   str  PK |
| gender     'M'/'F' |                       | title      string  |                   +----------------+
| age        int*    |                       | year       int     |
| occupation int*    |                       +--------------------+
+--------------------+

6040 User nodes | 1,000,209 RATED edges | 3883 Movie nodes | 6408 HAS_GENRE edges | 18 Genre nodes

* age and occupation are MovieLens category codes: age holds the lower bound of a
  bracket (1 = "under 18", 18 = "18-24", 25 = "25-34", 35 = "35-44", 45 = "45-49",
  50 = "50-55", 56 = "56+"), occupation is an enum 0-20
  (0 = "other", 1 = "academic/educator", ..., 20 = "writer").
```

### 1. Which entities became nodes, which became edges? Why?

- User, Movie, and Genre became nodes. Each is an entity with its own
  identity and attributes that queries look up, filter, and return
  directly:
  - a user by `userId`, with demographic codes
  - a movie by `movieId`, with title and year
  - a genre as one addressable node, for a closed set of 18 names
- RATED and HAS_GENRE became edges. Each is a fact that binds exactly two
  nodes and has no identity of its own:
  - a rating is meaningless without its user and movie, and happens
    exactly once per (user, movie) pair in this dataset
  - a genre tag is one fact about one movie and one genre
- The split follows the queries in parts 3 to 5: all of them are index
  lookups on a node key, followed by traversals over exactly these two edge
  types.

### 2. Rating as an edge, or a separate Rating node?

- A separate `(:Rating)` node has real advantages:
  - can connect to more than two things (tags, review text, submitting
    device)
  - rating history is natural: one node per rating event
  - Neo4j allows parallel RATED edges between the same pair; with edges
    only, a MERGE-based load and every aggregation has to dedupe or pick
    the latest one
- The edge trades that flexibility for compactness and speed:
  - one hop instead of two per lookup
  - no extra million nodes, in a graph with about 10,000 User and Movie
    nodes combined
- For this dataset, the edge wins. None of the node's advantages apply
  here:
  - MovieLens 1M is a static snapshot with exactly one rating per pair
  - ratings connect to nothing besides one user and one movie
  - every query in parts 3 and 5 traverses user-to-movie
  - the GDS projections in part 5 expect a weighted user-movie
    relationship, which projects directly from an edge

### 3. Why genres as separate Genre nodes, not a list property on Movie?

- With a list property (`Movie.genres = ["Drama", "War"]`), "all Thriller
  movies" means scanning all 3883 movies and checking each list. Neo4j
  cannot index into the middle of an array for this.
- With a Genre node, the same question is one indexed lookup on
  `Genre.name`, then pointer traversal to connected movies. Drama reaches
  its 1603 movies, and one hop further, 354,529 RATED edges, without
  parsing a single string.
- Genre-level aggregation ("average rating per genre") becomes a plain
  traversal instead of an application-side string-splitting loop.
- Trade-off: frequent genres become supernodes. Drama carries 1603
  HAS_GENRE edges, Comedy 1200, so traversals through them fan out widely.
- Part 4 measures this cost. It is a query-tuning problem, not a reason to
  go back to a list property, which would force the same fan-out plus
  string parsing on every request.

---

## Part 2. Data loading

- Queries are in `part2_load.cypher`.
- `convert.py` rewrites the `::`-separated Latin-1 `.dat` files as UTF-8
  CSV into `./import`, and drops the unused zip column.

1. **Users.** `LOAD CSV WITH HEADERS` reads `users.csv`. `MERGE` keyed on
   `userId` creates each user once; `SET` writes the demographic
   properties. `toInteger()` is needed because LOAD CSV delivers strings.
   `MERGE` instead of `CREATE` makes the script safe to re-run: a second
   run matches existing nodes instead of duplicating them.
2. **Movies.** Same pattern, keyed on `movieId`. The release year is
   embedded in the title ("Toy Story (1995)"), so
   `substring(row.title, size(row.title) - 5, 4)` cuts it out, guarded by a
   `CASE` for titles that do not end with `)`.
3. **Indexes, before any edge load.** Uniqueness constraints on
   `User.userId`, `Movie.movieId`, and `Genre.name` each create a backing
   index and guarantee no duplicate nodes. They sit before both edge
   loads, so every node lookup during edge creation is an index seek.
   Without them, each of the million rating rows would trigger two label
   scans.
4. **Genres.** `split(row.genres, '|')` plus `UNWIND` turns
   "Action|Thriller" into one row per genre name. `MERGE` creates each
   Genre node once and each HAS_GENRE edge once.
5. **Ratings.** One million edges do not fit one transaction, so
   `apoc.periodic.iterate` commits batches of 10,000. `parallel: false`,
   because concurrent threads that `MERGE` relationships can deadlock while
   locking the same user or movie node; sequential batches are safe. Nodes
   are found with `MATCH`, not `MERGE`, since they already exist: `MATCH`
   on a constrained property is a pure index seek.

Load result: 101 batches, 1,000,209 rows, zero errors.

| users | movies | genres | ratings |
|---|---|---|---|
| 6040 | 3883 | 18 | 1000209 |

---

## Part 3. Queries

Queries are in `queries/part3.cypher`. Each screenshot shows the query and
the first rows of its live result.

**Query 1. Thriller movies with average rating above 4.0.**
- Starts from the indexed Genre node, fans out to its movies and their
  ratings.
- Aggregates `avg` and `count` per movie in one pass.
- Filters on the average after aggregation, since the threshold applies to
  the aggregate.
- Ratings count is returned too, so an average backed by few votes is
  visible.
- Returns 52 movies.

![Query 1](screenshots/part3_query1.png)

**Query 2. Users with more than 50 five-star ratings.**
- The `rating = 5` filter sits before aggregation, so the count only
  touches five-star edges.
- The `> 50` filter sits after, since it describes the count.
- Returns 1390 users.

![Query 2](screenshots/part3_query2.png)

**Query 3. Movies both user 1 and user 2 rated at least 4.**
- Two indexed anchor lookups, joined through the shared movie variable.
- Two relationship variables needed, since each edge carries its own
  rating to filter and return.
- Returns 6 movies.

![Query 3](screenshots/part3_query3.png)

**Query 4. Genres by average rating and ratings count.**
- Joins each genre to every rating of its movies, computes both aggregates
  in one stage.
- An average only means something next to the number of votes behind it.
- All 18 genres returned. Film-Noir first (4.075), Horror last (3.215).

![Query 4](screenshots/part3_query4.png)

**Query 5. Recommendations for user 1, from similar-taste peers.**
Classic collaborative filtering, four stages:
- Expand to peers who co-liked the target's movies.
- Keep the 50 peers with the largest overlap (`WITH ... ORDER BY ... LIMIT
  50` caps the next hop's fan-out and keeps the signal meaningful).
- Pull those peers' other liked movies.
- Drop everything the target has already rated, with `NOT EXISTS`.
- Score by the number of distinct peers per candidate.
- Top result: The Shawshank Redemption, recommended by 47 of the 50 peers.

![Query 5](screenshots/part3_query5.png)

**Query 6. Shortest chain between two users, through co-rated movies.**
- `shortestPath` runs a bidirectional breadth-first search over RATED
  edges, capped at 12 hops.
- The RETURN maps each node to "User id" or the movie title.
- Pair (1, 6040) connects at length 2, through Saving Private Ryan.
- A second pair of minimum-activity users (572, 665; 20 ratings each)
  shares no movie, connects at length 4 through one intermediary.

![Query 6](screenshots/part3_query6.png)

**What does path length mean here?**
- RATED only joins Users to Movies, so every path alternates User, Movie,
  User, and ends on a User. The length between two users is always even.
- Length 2: the two users rated the same movie.
- Length 4: they share no movie, but one intermediary user rated a movie
  in common with each of them.
- Length 6: needs two intermediaries.
- Each increment of 2 adds one intermediate user. Intermediaries =
  (length - 2) / 2, the degrees of separation between the two users'
  tastes.

---

## Part 4. Supernodes

- Queries are in `queries/part4_supernodes.cypher`.
- The step-1 scan runs over the whole graph with no label filter, since a
  supernode can be any node type, and degree is a derived value the
  `COUNT { }` subquery computes per node.
- `coalesce` builds a display name, since User nodes have neither `title`
  nor `name`.
- Four supporting queries break the picture down by label:
  - Query A ranks movies by degree, which for a movie sits within a few
    edges of its rating count (American Beauty: 3428 RATED plus 2
    HAS_GENRE).
  - Query B ranks users, where degree is exactly the number of ratings
    given (RATED is their only edge type).
  - Query C lists all 18 genres without a LIMIT, since the label is small
    and the task hints at inspecting it.
  - Query D groups per-node degree by label. Its side-by-side averages and
    extremes reveal that Genre is a hub as a whole label, not through one
    outlier node.

### 1. Which nodes are supernodes, how many edges do they have?

- 249 of 9941 nodes exceed 1000 edges, almost exactly the top 2.5% (97.5th
  percentile of per-node degree: 1002 by `percentileCont`, 1004 by
  `percentileDisc`).
- Movies: 207 above the threshold. Led by American Beauty (1999), 3430
  edges; the three Star Wars episodes (2995, 2995, 2888); Jurassic Park
  (2675).
- Users: 40 above the threshold. Led by user 4169, 2314 ratings, 60% of
  the catalog.
- Genres: only Drama (1603) and Comedy (1200) cross the threshold, but the
  label as a whole is a hub by construction: 6408 edges over 18 nodes
  gives an average degree of 356, higher than Movie (259) or User (166).

### 2. Why is a query on a supernode slower than on a normal node with the same indexes?

- The index only answers "where is this node", and does nothing for what
  follows.
- Profiled live: `NodeUniqueIndexSeek` for American Beauty costs 2 db
  hits, identical to a low-degree movie.
- The expansion is the difference: walking the relationship chain costs
  3431 db hits for the supernode against 19 for a movie with 16 ratings.
  The endpoint label filter pays per expanded row again.
- Total: 6861 against 37 db hits, about 185 times more work for the same
  Cypher. The cost grows linearly with degree.
- It compounds in multi-hop patterns: one more hop from American Beauty
  through its two genres reaches 2576 movies, two thirds of the catalog,
  at 5617 db hits.

### 3. Which strategy fits this dataset? What about genre nodes?

- Genre nodes are hubs by construction, and no index fixes fan-out. First
  rule: never use Genre as an intermediate hop in similarity traversals.
  Through a shared genre, American Beauty "resembles" 66% of the catalog,
  which is no signal at all.
- Genre works as a terminal filter only. Similarity should route through
  RATED co-occurrence, as query 5 of part 3 and the CO_RATED graph of
  part 5 do.
- Filtering early on selective relationship properties (`rating >= 4`
  before expanding) helps User and Movie hubs, but not Genre, whose edges
  carry no properties.
- Best-fitting strategy overall: materializing aggregates. The hot queries
  here (top-rated movies, average per movie, genre popularity) recompute
  the same numbers over a hub's edges on every request. Storing
  `avgRating` and `ratingsCount` on Movie turns an O(degree) walk into an
  O(1) property read, while raw edges stay available for queries that need
  per-rating detail.

---

## Part 5. Graph algorithms with GDS

- Queries are in `queries/part5_gds.cypher`.
- GDS does not run on the stored graph directly. Each section:
  materializes helper edges with Cypher, projects them into an in-memory
  GDS graph, runs the algorithm, then removes both afterward. Cleanup was
  verified after each section.

### 5.1 PageRank

- A probe counts the candidate co-rating pairs first: 3,481,384, so
  `LIMIT 50000` keeps the heaviest 1.4%.
- Step 1 (given) materializes CO_RATED edges between movies rated >= 4 by
  the same user, weighted by the number of such users.
- Step 2 (given) projects the graph undirected, with the weight.
- Step 3 runs `gds.pageRank.stream` with `relationshipWeightProperty:
  'weight'`, so a pair co-liked by many users counts for more.
  `gds.util.asNode` maps ids back to titles.
- Step 4 (given) drops the projection and the edges.

Top 10:

| rank | title | PageRank |
|---|---|---|
| 1 | American Beauty (1999) | 9.659 |
| 2 | Star Wars: Episode IV - A New Hope (1977) | 9.136 |
| 3 | Star Wars: Episode V - The Empire Strikes Back (1980) | 9.100 |
| 4 | Raiders of the Lost Ark (1981) | 7.939 |
| 5 | Fargo (1996) | 7.032 |
| 6 | Silence of the Lambs, The (1991) | 6.714 |
| 7 | Godfather, The (1972) | 6.314 |
| 8 | Shawshank Redemption, The (1994) | 6.295 |
| 9 | Matrix, The (1999) | 6.288 |
| 10 | Sixth Sense, The (1999) | 6.246 |

The network PageRank runs on, sampled among the most-rated movies (orange
nodes are the top 10 above):

![CO_RATED movie graph](screenshots/part5_corated_graph.png)

**What does a high PageRank mean here?**
- High PageRank is not the same as raw popularity, which is just degree
  (the rating count).
- PageRank is recursive: a movie scores high when it is co-liked with many
  movies that are themselves well-connected. The top goes to consensus
  movies bridging otherwise separate audience clusters.
- The two rankings diverge on real movies: Jurassic Park is fifth in the
  whole dataset by rating count (2672), yet absent from the PageRank top
  10. The Godfather, with far fewer ratings (2223), ranks seventh: its
  audience overlaps drama, crime, and thriller clusters at once, while
  Jurassic Park's co-liking edges stay inside the blockbuster
  neighborhood.
- A much-rated movie with a narrow audience keeps low PageRank, since its
  edges point back into one small cluster.

### 5.2 Community detection with Louvain

- A probe estimates the user-user pair count as the sum of C(raters, 2)
  per movie: about 190.8 million at threshold >= 4.
- The actual >= 4 materialization was run and failed on the 1.4 GiB
  transaction memory limit, so per the task's own fallback, the threshold
  was raised to `= 5` (about 47 million candidates). Everything below
  reflects that graph.
- Step 2 (given) projects it undirected.
- Step 3 runs `gds.louvain.write` once, so the reported modularity and the
  stored `u.community` come from the same run (Louvain is nondeterministic).
- Step 4 aggregates community sizes, profiles the top-3 genres for each of
  the 10 largest communities, and ranks distinctive genres by lift against
  the global genre share. Top community IDs are computed dynamically,
  since they change between runs.

Result: 4574 communities, modularity 0.1674. The 10 largest:

| rank | community | size | top-3 genres by high-rating count |
|---|---|---|---|
| 1 | 4276 | 687 | Drama, Comedy, Action |
| 2 | 4168 | 360 | Drama, Comedy, Romance |
| 3 | 5681 | 323 | Comedy, Drama, Action |
| 4 | 2927 | 100 | Drama, Comedy, Action |
| 5-10 | 7, 4, 8, 5, 6, 2 | 1 each | one user's rating history |

- Only 4 communities have more than one member. Only the top 50,000 pairs
  survived materialization, 4570 of 6040 users (76%) got no SIMILAR edge,
  and Louvain makes each of them a singleton.
- The modularity of 0.167 is modest in absolute terms (sharply separated
  graphs often exceed 0.3). Fits one dominant mainstream cluster with soft
  borders.
- Raw genre counts barely separate the real communities (Drama and Comedy
  top all of them), so the distinguishing view is lift: the genre's share
  inside the community, divided by its global share.

| community | size | distinctive genres by lift |
|---|---|---|
| 4276 | 687 | Documentary (1.17), Horror (1.10), Crime (1.10) |
| 4168 | 360 | Film-Noir (1.72), Documentary (1.64), Musical (1.46) |
| 5681 | 323 | Children's (1.33), Fantasy (1.27), Action (1.25) |
| 2927 | 100 | Documentary (2.12), Drama (1.20), Crime (1.20) |

![Communities](screenshots/part5_communities.png)

**1. Do the clusters match intuitive groups?**
- Partly.
- The largest community (4276) tracks the global baseline, every lift near
  1: a mainstream group with no distinct taste.
- The smaller ones differ once shares replace counts: 5681 leans family
  and blockbuster (Children's, Fantasy, Action); 4168 leans classic and
  arthouse (Film-Noir, Documentary, Musical); small 2927 over-indexes on
  Documentary at 2.12 times baseline.
- Pattern: a mainstream majority plus niche groups. The "action fans
  versus arthouse lovers" intuition shows up only in genre shares, never
  in raw counts.

**2. How was this checked?**
- By computing each genre's share of a community's high ratings, dividing
  by the genre's global share to get lift, and comparing communities by
  their most over-represented genres.
- Singleton count cross-checked: users with no SIMILAR edge number exactly
  4570, matching the community count arithmetic (4570 + 4 = 4574).
- Four independent Louvain runs produced the same mainstream-plus-niches
  structure, with different IDs and sizes. The picture is stable even
  though the partition is not deterministic.

### 5.3 Shortest path between users (Dijkstra)

- The same graph is re-projected as `userGraph`, reusing the SIMILAR edges
  from 5.2 (the file notes a fresh start needs 5.2 step 1 re-run first).
- One semantic note: `SIMILAR.weight` counts co-liked movies, so higher
  weight means closer users, while Dijkstra minimizes cost. The weighted
  runs are kept to show that inversion; the unweighted runs (every edge
  costs 1) answer the small-world question.
- The pair (1, 6040) was tried first and returns nothing: user 1 has no
  SIMILAR edges, the price of keeping only 50,000 pairs.
- Four hand-picked connected pairs were measured, plus a deterministic
  10-pair sample drawn across the id range of the ~1470 connected users (a
  convenience sample by user id, not a random or topology-aware one):

| pair | unweighted path | weighted path |
|---|---|---|
| 4169, 4277 (heavy raters) | [4169, 4277], cost 1 | [4169, 5952, 4277], cost 64 |
| 3306, 3073 (light raters) | [3306, 5100, 4277, 3073], cost 3 | [3306, 5100, 2246, 4277, 3073], cost 128 |
| 5000, 6040 | [5000, 839, 6040], cost 2 | [5000, 1698, 6040], cost 67 |
| 1680, 5000 | [1680, 5000], cost 1 | [1680, 5000], cost 46 |

- The weighted column shows the inversion: for the first two pairs,
  Dijkstra routes around the direct edge, whose high weight reads as high
  cost.
- The 10 sampled pairs all connect at 1 to 3 hops (one direct, eight
  2-hop, one 3-hop).

The measured paths as a graph:

![Dijkstra paths](screenshots/part5_paths.png)

**1. How small-world is this dataset?**
- Inside the connected core, very: all 14 connected pairs resolve in 1 to
  3 hops (0 to 2 intermediaries), including pairs whose endpoints sit in
  different Louvain communities.
- A few well-connected users (53, 4277, 5795) reappear as the bridge in
  unrelated paths, typical hub behavior.
- Caveat: 76% of users have no SIMILAR edge at all, so "small world"
  describes the ~1470-user core. The (1, 6040) pair shows the failure
  mode, with an empty result.

**2. Average path length, and does the six-handshakes hypothesis hold?**
- Over the 14 connected pairs, the average is 1.93 hops, just under one
  intermediary.
- That is comfortably inside six degrees, though partly by construction:
  keeping only the 50,000 most similar pairs concentrates edges in a dense
  core, where short paths are expected.
- Users outside the core are not "more than six handshakes away". They
  are simply unreachable in this graph, a different statement.
- The hypothesis holds for the measurable core, while the graph
  construction decides who is in it.

---

## Part 6. Analysis and conclusions

### 1. Graph vs SQL

- Queries 1, 2, and 4 of part 3 translate to plain GROUP BY SQL. Query 3
  is a three-way join.
- Queries 5 and 6 chase relationships to a variable depth, which a
  relational engine has to fake.
- Query 6 (shortest chain, profiled at 78 db hits live) uses a
  bidirectional breadth-first search that SQL lacks as a primitive.
- Reproducing it means materializing a co-rating adjacency by self-joining
  the ratings table on movie_id. That join churns through roughly 408
  million unordered pair rows on this dataset (each user pair counted once
  per movie it shares, the most-rated movie alone contributing 5.87
  million; both measured live; the literal SQL below emits both
  directions, doubling the raw row count), before `DISTINCT` collapses
  them to at most C(6040, 2), about 18.2 million adjacency rows. Then a
  recursive CTE has to expand hop by hop with manual cycle protection:

```sql
CREATE TEMP TABLE user_adjacency AS
SELECT DISTINCT r1.user_id AS u1, r2.user_id AS u2
FROM ratings r1
JOIN ratings r2 ON r1.movie_id = r2.movie_id AND r1.user_id <> r2.user_id;

WITH RECURSIVE bfs(user_id, path, depth) AS (
    SELECT 1, ARRAY[1], 0
    UNION ALL
    SELECT a.u2, bfs.path || a.u2, bfs.depth + 1
    FROM bfs
    JOIN user_adjacency a ON a.u1 = bfs.user_id
    WHERE NOT a.u2 = ANY(bfs.path)   -- cycle protection; no index helps this
      AND bfs.depth < 6
)
SELECT user_id, path, depth FROM bfs
WHERE user_id = 6040 ORDER BY depth LIMIT 1;
```

- Query 5 is the same problem, smaller: Cypher stages the top-50-peers cut
  between hops, while the natural SQL is a triple self-join of a
  million-row table whose planner cannot know to restrict to the best
  peers before the third join.
- Measured live: the first join step for user 1 produces 40,602 rows over
  5676 peers. The third join, before the peer cap and the `NOT EXISTS`
  exclusion, produces 567,262 rows:

```sql
SELECT m.title, COUNT(DISTINCT r2.user_id) AS score
FROM ratings r1
JOIN ratings r2 ON r2.movie_id = r1.movie_id
               AND r2.user_id <> r1.user_id AND r2.rating >= 4
JOIN ratings r3 ON r3.user_id = r2.user_id AND r3.rating >= 4
JOIN movies  m  ON m.movie_id = r3.movie_id
WHERE r1.user_id = 1 AND r1.rating >= 4
  AND NOT EXISTS (SELECT 1 FROM ratings r4
                  WHERE r4.user_id = 1 AND r4.movie_id = r3.movie_id)
GROUP BY m.movie_id, m.title
ORDER BY score DESC, m.title
LIMIT 10;
```

### 2. Where the graph loses

- Full-table aggregation and reporting fit a relational store better on
  this same data. "Average rating per month across all users" ignores
  relationship structure entirely: a SQL engine scans two columns
  sequentially, where Neo4j walks a million relationships one at a time
  (the query 1 profile already costs 381,858 db hits for one genre).
- Bulk export works against the grain the same way: a flat ratings table
  dumps with one sequential scan, while the graph re-materializes endpoint
  properties per relationship.
- Ad-hoc filters on unindexed properties ("movies before 1990 with over
  200 ratings" on the unindexed `Movie.year`) degrade to label scans.
  Mature SQL planners handle scans, partial indexes, and predicate
  pushdown better.
- Storage is measurable: this Neo4j store takes 139 MB on disk against 22
  MB for the equivalent flat `ratings.csv`, roughly a factor of six, which
  becomes page-cache pressure at query time.
- Reporting constructs make the same point concretely: "ratings per genre
  per year with subtotals per genre and a grand total" is one `GROUP BY
  ROLLUP(genre, year)` in SQL. Cypher has no ROLLUP, and needs three
  separate aggregation passes stitched with UNION to produce the same
  rows.

### 3. Schema improvements

**Precomputed rating aggregates on Movie (speeds up queries 1 and 4).**
- Both queries re-aggregate a million edges on every run.
- Storing `ratingsCount`, `ratingsSum`, and `avgRating` per movie
  (maintained incrementally or by a periodic job) turns query 1 into a
  label scan plus property filter, with a range index on `avgRating`
  making the `> 4.0` cut an index seek.
- Query 4 specifically needs the stored sum: averaging per-movie averages
  would silently replace the rating-weighted genre average with an
  average of movie averages. `sum(ratingsSum) / sum(ratingsCount)` over a
  genre's movies reproduces the current semantics exactly, and touches at
  most 1603 nodes instead of a million edges.
- Cost: staleness between refreshes, and a second write per new rating.

**Materialized SIMILAR or CO_RATED edges (speeds up queries 5 and 6).**
- Query 5 spends about 1.79 million db hits rebuilding the peer-overlap
  ranking on every call. A nightly similarity job writing SIMILAR edges
  collapses that into one hop, `User-[:SIMILAR]->Peer-[:RATED]->Movie`.
- Query 6 profits the same way: this pair resolves cheaply since the users
  share a movie, but sparse pairs force expansion through the full
  bipartite graph, and a denser precomputed edge set gives `shortestPath`
  far fewer edges per hop.
- Trade-off, both shown live in part 5: construction is expensive (the
  materialization is exactly the step that hit the memory limit and took
  minutes), and the edge set goes stale between refreshes. Every new
  rating silently shifts similarities that the stored edges will not
  reflect until the next nightly run, plus 50,000 extra relationships of
  permanent storage.
