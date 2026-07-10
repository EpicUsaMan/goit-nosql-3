// Part 3 - queries; explanations are in README.md.

// Query 1: Thriller movies with average rating above 4.0.
MATCH (g:Genre {name: 'Thriller'})<-[:HAS_GENRE]-(m:Movie)<-[r:RATED]-()
WITH m, avg(r.rating) AS avgRating, count(r) AS ratingsCount
WHERE avgRating > 4.0
RETURN m.title AS title, round(avgRating, 2) AS averageRating, ratingsCount
ORDER BY averageRating DESC;

// Query 2: users who gave rating 5 to more than 50 movies.
MATCH (u:User)-[r:RATED]->(m:Movie)
WHERE r.rating = 5
WITH u, count(r) AS fiveStarCount
WHERE fiveStarCount > 50
RETURN u.userId AS userId, fiveStarCount
ORDER BY fiveStarCount DESC;

// Query 3: movies both user 1 and user 2 rated 4 or higher.
MATCH (u1:User {userId: 1})-[r1:RATED]->(m:Movie)<-[r2:RATED]-(u2:User {userId: 2})
WHERE r1.rating >= 4 AND r2.rating >= 4
RETURN m.title AS title, r1.rating AS user1_rating, r2.rating AS user2_rating
ORDER BY title;

// Query 4: average rating and ratings count per genre, all 18 genres.
MATCH (g:Genre)<-[:HAS_GENRE]-(:Movie)<-[r:RATED]-()
WITH g.name AS genre, avg(r.rating) AS avg_rating, count(r) AS ratings_count
RETURN genre, round(avg_rating, 3) AS avg_rating, ratings_count
ORDER BY avg_rating DESC;

// Query 5: movies user 1 has not rated but the 50 most similar users
// (by count of co-liked movies) rated 4 or higher, top 10 by peer votes.
MATCH (target:User {userId: 1})-[r1:RATED]->(m:Movie)<-[r2:RATED]-(peer:User)
WHERE r1.rating >= 4 AND r2.rating >= 4 AND peer <> target
WITH target, peer, count(m) AS overlap
ORDER BY overlap DESC
LIMIT 50
MATCH (peer)-[r3:RATED]->(rec:Movie)
WHERE r3.rating >= 4 AND NOT EXISTS { (target)-[:RATED]->(rec) }
WITH rec, count(DISTINCT peer) AS score
ORDER BY score DESC, rec.title ASC
LIMIT 10
RETURN rec.title AS title, score;

// Query 6: shortest chain between two users through co-rated movies.
MATCH p = shortestPath((u1:User {userId: 1})-[:RATED*..12]-(u2:User {userId: 6040}))
RETURN [n IN nodes(p) | CASE WHEN n:User THEN 'User ' + n.userId ELSE n.title END] AS chain,
       length(p) AS pathLength;

// Query 6, second pair: two minimum-activity users (20 ratings each),
// connected through one intermediary instead of a shared movie.
MATCH p = shortestPath((u1:User {userId: 572})-[:RATED*..12]-(u2:User {userId: 665}))
RETURN [n IN nodes(p) | CASE WHEN n:User THEN 'User ' + n.userId ELSE n.title END] AS chain,
       length(p) AS pathLength;
