// Part 4 - supernode detection; explanations are in README.md.

// Step 1: nodes of any label with more than 1000 edges, top 20 by degree.
MATCH (n)
WITH n, COUNT { (n)--() } AS degree
WHERE degree > 1000
RETURN labels(n) AS labels,
       coalesce(n.title, n.name, 'User ' + toString(n.userId)) AS name,
       degree
ORDER BY degree DESC LIMIT 20;

// Supporting A: top 10 Movie nodes by degree (effectively rating count).
MATCH (m:Movie)
WITH m, COUNT { (m)--() } AS degree
RETURN m.title AS movie, degree
ORDER BY degree DESC LIMIT 10;

// Supporting B: top 10 User nodes by degree (equals number of ratings given).
MATCH (u:User)
WITH u, COUNT { (u)--() } AS degree
RETURN u.userId AS userId, degree
ORDER BY degree DESC LIMIT 10;

// Supporting C: all 18 Genre nodes by degree (movies carrying the tag).
MATCH (g:Genre)
WITH g, COUNT { (g)--() } AS degree
RETURN g.name AS genre, degree
ORDER BY degree DESC;

// Supporting D: degree distribution per label.
MATCH (n)
WHERE n:User OR n:Movie OR n:Genre
WITH labels(n)[0] AS label, COUNT { (n)--() } AS degree
RETURN label,
       count(*) AS nodeCount,
       round(avg(degree), 2) AS avgDegree,
       max(degree) AS maxDegree,
       min(degree) AS minDegree
ORDER BY avgDegree DESC;
