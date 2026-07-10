// Part 5 - GDS algorithms: PageRank (5.1), Louvain (5.2), Dijkstra (5.3).

// ------------------------- 5.1 PageRank -------------------------

// Probe: count candidate co-rating pairs before materializing (3,481,384).
MATCH (m1:Movie)<-[r1:RATED]-(u:User)-[r2:RATED]->(m2:Movie)
WHERE r1.rating >= 4 AND r2.rating >= 4 AND id(m1) < id(m2)
WITH m1, m2, count(u) AS weight
WHERE size([(m1)<-[:RATED]-() | 1]) > 20
  AND size([(m2)<-[:RATED]-() | 1]) > 20
RETURN count(*) AS candidatePairs;

// Step 1 (given): materialize the 50,000 heaviest CO_RATED edges.
MATCH (m1:Movie)<-[r1:RATED]-(u:User)-[r2:RATED]->(m2:Movie)
WHERE r1.rating >= 4 AND r2.rating >= 4 AND id(m1) < id(m2)
WITH m1, m2, count(u) AS weight
WHERE size([(m1)<-[:RATED]-() | 1]) > 20
  AND size([(m2)<-[:RATED]-() | 1]) > 20
WITH m1, m2, weight
ORDER BY weight DESC
LIMIT 50000
MERGE (m1)-[co:CO_RATED]-(m2)
SET co.weight = weight;

// Step 2 (given): project the Movie / CO_RATED graph into GDS memory.
CALL gds.graph.project(
  'movieGraph',
  'Movie',
  { CO_RATED: { orientation: 'UNDIRECTED', properties: 'weight' } }
)
YIELD graphName, nodeCount, relationshipCount;

// Step 3: weighted PageRank, top 10 movies by score.
CALL gds.pageRank.stream('movieGraph', { relationshipWeightProperty: 'weight' })
YIELD nodeId, score
WITH gds.util.asNode(nodeId) AS movie, score
RETURN movie.title AS title, round(score * 1000) / 1000 AS pagerank_score
ORDER BY pagerank_score DESC
LIMIT 10;

// Step 4 (given): drop the projection and the temporary edges.
CALL gds.graph.drop('movieGraph');
MATCH ()-[co:CO_RATED]-() DELETE co;


// ------------------------- 5.2 Louvain -------------------------

// Probe: estimate user-user pairs as sum of C(raters, 2) per movie (~190.8M at >= 4).
MATCH (m:Movie)<-[r:RATED]-(u:User) WHERE r.rating >= 4
WITH m, count(u) AS n
RETURN avg(n) AS avgRatersPerMovie, max(n) AS maxRatersPerMovie,
       sum(n*(n-1)/2) AS estimatedPairs;

// Step 1 (given skeleton): materialize the 50,000 heaviest SIMILAR edges;
// rating = 5 instead of >= 4 because the >= 4 version exceeds the 1.4 GiB
// transaction memory limit (task-sanctioned fallback).
MATCH (u1:User)-[r1:RATED]->(m:Movie)<-[r2:RATED]-(u2:User)
WHERE r1.rating = 5 AND r2.rating = 5 AND id(u1) < id(u2)
WITH u1, u2, count(m) AS weight
WITH u1, u2, weight
ORDER BY weight DESC
LIMIT 50000
MERGE (u1)-[sim:SIMILAR]-(u2)
SET sim.weight = weight;

// Step 2 (given): project the User / SIMILAR graph.
CALL gds.graph.project(
  'userSimilarity',
  'User',
  { SIMILAR: { orientation: 'UNDIRECTED', properties: 'weight' } }
) YIELD graphName, nodeCount, relationshipCount;

// Step 3: one Louvain write call stores u.community and reports the same
// run's modularity (recorded run: 4574 communities, modularity 0.1674).
CALL gds.louvain.write('userSimilarity', {
  relationshipWeightProperty: 'weight',
  writeProperty: 'community'
})
YIELD communityCount, modularity, nodePropertiesWritten
RETURN communityCount, modularity, nodePropertiesWritten;

// Step 4a: the 10 largest communities by size.
MATCH (u:User)
WHERE u.community IS NOT NULL
WITH u.community AS community, count(u) AS size
RETURN community, size
ORDER BY size DESC
LIMIT 10;

// Cross-check: users with no SIMILAR edge become singleton communities (4570).
MATCH (u:User) WHERE NOT (u)-[:SIMILAR]-() RETURN count(u) AS usersWithNoSimilarEdge;

// Step 4b: top-3 genres by high-rating count for each of the 10 largest
// communities (IDs are computed, not hardcoded: Louvain is nondeterministic).
MATCH (u:User)
WHERE u.community IS NOT NULL
WITH u.community AS community, count(u) AS size
ORDER BY size DESC LIMIT 10
WITH collect({community: community, size: size}) AS top10
UNWIND top10 AS t
MATCH (u:User {community: t.community})-[r:RATED]->(:Movie)-[:HAS_GENRE]->(g:Genre)
WHERE r.rating >= 4
WITH t, g.name AS genre, count(*) AS cnt
ORDER BY t.size DESC, cnt DESC
WITH t, collect(genre + ' (' + toString(cnt) + ')') AS ranked
RETURN t.community AS community, t.size AS size, ranked[0..3] AS top3ByRawCount
ORDER BY size DESC;

// Step 4c: baseline genre share across all high ratings.
MATCH (u:User)-[r:RATED]->(:Movie)-[:HAS_GENRE]->(g:Genre)
WHERE r.rating >= 4
WITH g.name AS genre, count(*) AS cnt
WITH collect({genre: genre, cnt: cnt}) AS genreCounts, sum(cnt) AS total
UNWIND genreCounts AS gc
RETURN gc.genre AS genre, gc.cnt AS cnt, round(100.0*gc.cnt/total, 2) AS sharePct
ORDER BY cnt DESC;

// Step 4d: top-3 distinctive genres per real community, ranked by lift
// (community genre share divided by the baseline share from 4c).
MATCH (u:User)-[r:RATED]->(:Movie)-[:HAS_GENRE]->(g:Genre)
WHERE r.rating >= 4
WITH g.name AS genre, count(*) AS cnt
WITH collect({genre: genre, cnt: cnt}) AS genreCounts, sum(cnt) AS total
UNWIND genreCounts AS gc
WITH gc.genre AS genre, 1.0*gc.cnt/total AS baseShare
WITH collect({genre: genre, baseShare: baseShare}) AS baseline
MATCH (u:User)
WHERE u.community IS NOT NULL
WITH baseline, u.community AS community, count(u) AS size
WHERE size > 1
WITH baseline, community, size
ORDER BY size DESC LIMIT 4
WITH baseline, collect(community) AS topCommunities
MATCH (u:User)-[r:RATED]->(:Movie)-[:HAS_GENRE]->(g:Genre)
WHERE r.rating >= 4 AND u.community IN topCommunities
WITH baseline, u.community AS community, g.name AS genre, count(*) AS cnt
WITH baseline, community, collect({genre: genre, cnt: cnt}) AS genreCounts, sum(cnt) AS totalHigh
UNWIND genreCounts AS gc
WITH baseline, community, gc.genre AS genre, gc.cnt AS cnt, 1.0*gc.cnt/totalHigh AS commShare
UNWIND baseline AS b
WITH community, genre, cnt, commShare, b
WHERE b.genre = genre
WITH community, genre, cnt, round(100*commShare, 2) AS sharePct, round(commShare / b.baseShare, 2) AS lift
ORDER BY community, lift DESC
WITH community, collect({genre: genre, cnt: cnt, sharePct: sharePct, lift: lift}) AS ranked
RETURN community, ranked[0..3] AS top3ByLift
ORDER BY community;

// Step 5 (given): drop the projection; the SIMILAR edge delete from the
// skeleton is deferred to the end of 5.3, which reuses the edges.
CALL gds.graph.drop('userSimilarity') YIELD graphName;


// ------------------------- 5.3 Dijkstra -------------------------

// 5.3 reuses the SIMILAR edges from 5.2; if they were already deleted,
// re-run 5.2 step 1 before projecting.
CALL gds.graph.project(
  'userGraph',
  'User',
  { SIMILAR: { orientation: 'UNDIRECTED', properties: 'weight' } }
) YIELD graphName, nodeCount, relationshipCount;

// First pair tried, (1, 6040): empty result, user 1 has no SIMILAR edges.
MATCH (source:User {userId: 1}), (target:User {userId: 6040})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Pair A weighted (4169, 4277): weight = similarity, so weighted cost is
// semantically inverted; the unweighted runs are the meaningful ones.
MATCH (source:User {userId: 4169}), (target:User {userId: 4277})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target, relationshipWeightProperty: 'weight' })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Pair A unweighted: two heavy raters.
MATCH (source:User {userId: 4169}), (target:User {userId: 4277})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Pair B weighted: two light raters.
MATCH (source:User {userId: 3306}), (target:User {userId: 3073})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target, relationshipWeightProperty: 'weight' })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Pair B unweighted.
MATCH (source:User {userId: 3306}), (target:User {userId: 3073})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Pair C weighted: ids close to the first candidates.
MATCH (source:User {userId: 5000}), (target:User {userId: 6040})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target, relationshipWeightProperty: 'weight' })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Pair C unweighted.
MATCH (source:User {userId: 5000}), (target:User {userId: 6040})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Pair D weighted: direct-edge pair.
MATCH (source:User {userId: 1680}), (target:User {userId: 5000})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target, relationshipWeightProperty: 'weight' })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Pair D unweighted.
MATCH (source:User {userId: 1680}), (target:User {userId: 5000})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target })
YIELD totalCost, nodeIds
RETURN [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path, size(nodeIds) - 2 AS intermediateUsers, totalCost;

// Wider sample: 10 pairs picked deterministically across the id range of
// the ~1470 users with SIMILAR edges (convenience sample by user id);
// the six-handshakes average uses these plus pairs A-D.
MATCH (u:User) WHERE (u)-[:SIMILAR]-()
WITH u.userId AS id ORDER BY id
WITH collect(id) AS ids
WITH ids, size(ids) AS n
WITH [i IN range(0, 9) | [ids[i * n / 20], ids[n - 1 - i * n / 25]]] AS pairs
UNWIND pairs AS p
MATCH (source:User {userId: p[0]}), (target:User {userId: p[1]})
CALL gds.shortestPath.dijkstra.stream('userGraph', { sourceNode: source, targetNode: target })
YIELD nodeIds, totalCost
RETURN p[0] AS fromUser, p[1] AS toUser,
       [nodeId IN nodeIds | gds.util.asNode(nodeId).userId] AS path,
       size(nodeIds) - 2 AS intermediateUsers, toInteger(totalCost) AS hops;

// Final cleanup (given): drop the projection and delete the SIMILAR edges.
CALL gds.graph.drop('userGraph') YIELD graphName;
MATCH ()-[sim:SIMILAR]-() DELETE sim;

// Verify cleanup: no projections, no SIMILAR edges left.
CALL gds.graph.list() YIELD graphName RETURN graphName;
MATCH ()-[sim:SIMILAR]-() RETURN count(sim) AS simCount;
