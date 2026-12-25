import 'package:flutter/material.dart';
import '../../../../core/movie_repository.dart';
import '../../../../theme/app_skin_manager.dart';
import '../../../../theme/life_tokens.dart';
import 'movie_detail_sheet.dart';
import 'movie_search_dialog.dart';

class MovieLibraryDashboard extends StatefulWidget {
  const MovieLibraryDashboard({super.key});

  @override
  State<MovieLibraryDashboard> createState() => _MovieLibraryDashboardState();
}

class _MovieLibraryDashboardState extends State<MovieLibraryDashboard>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final TextEditingController _filterController = TextEditingController();
  String _searchFilter = '';

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    _filterController.dispose();
    super.dispose();
  }

  List<Movie> _filterList(List<Movie> list, int tabIndex) {
    var filtered = list;
    if (_searchFilter.isNotEmpty) {
      final query = _searchFilter.toLowerCase();
      filtered = filtered.where((m) {
        return m.title.toLowerCase().contains(query) ||
            m.director.toLowerCase().contains(query) ||
            m.genres.toLowerCase().contains(query);
      }).toList();
    }

    switch (tabIndex) {
      case 1: // Watchlist
        final watchlistIds = MovieRepository.instance.watchlistIds.value;
        return filtered.where((m) => watchlistIds.contains(m.id)).toList();
      case 2: // Watched
        return filtered
            .where((m) => m.status.toUpperCase() == 'WATCHED')
            .toList();
      case 3: // Available
        return filtered
            .where((m) => m.status.toUpperCase() == 'AVAILABLE')
            .toList();
      default: // All
        return filtered;
    }
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    return Scaffold(
      backgroundColor: skin.bg0,
      body: Column(
        children: [
          // Compact single-row filter + TMDb search + refresh (no redundant AppBar!)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              LifeTokens.s12,
              LifeTokens.s8,
              LifeTokens.s8,
              LifeTokens.s4,
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _filterController,
                    style: TextStyle(color: skin.fg, fontSize: 14),
                    decoration: InputDecoration(
                      hintText: 'Filter movies, directors, genres...',
                      hintStyle: TextStyle(color: skin.textMuted, fontSize: 13),
                      prefixIcon: Icon(Icons.filter_list_rounded,
                          color: skin.textMuted, size: 19),
                      suffixIcon: _searchFilter.isNotEmpty
                          ? IconButton(
                              icon: Icon(Icons.clear_rounded,
                                  color: skin.textMuted, size: 18),
                              onPressed: () {
                                _filterController.clear();
                                setState(() => _searchFilter = '');
                              },
                            )
                          : null,
                      filled: true,
                      fillColor: skin.bg1,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 10),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(LifeTokens.r12),
                        borderSide: BorderSide.none,
                      ),
                    ),
                    onChanged: (val) =>
                        setState(() => _searchFilter = val.trim()),
                  ),
                ),
                const SizedBox(width: LifeTokens.s4),
                IconButton(
                  icon: Icon(Icons.add_circle_outline_rounded,
                      color: skin.accent, size: 23),
                  tooltip: 'Search & Add from TMDb',
                  onPressed: () => MovieSearchDialog.show(context),
                ),
                IconButton(
                  icon: Icon(Icons.refresh_rounded,
                      color: skin.textMuted, size: 21),
                  tooltip: 'Refresh Movies',
                  onPressed: () => MovieRepository.instance.refresh(),
                ),
              ],
            ),
          ),

          // Compact segmented filter tabs
          TabBar(
            controller: _tabController,
            indicatorColor: skin.accent,
            indicatorWeight: 2.5,
            labelColor: skin.accent,
            unselectedLabelColor: skin.textMuted,
            dividerColor: skin.fg.withValues(alpha: 0.08),
            labelStyle:
                const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5),
            tabs: const [
              Tab(height: 36, text: 'All'),
              Tab(height: 36, text: 'Watchlist'),
              Tab(height: 36, text: 'Watched'),
              Tab(height: 36, text: 'Available'),
            ],
          ),

          Expanded(
            child: ValueListenableBuilder<List<Movie>>(
              valueListenable: MovieRepository.instance.movies,
              builder: (context, movies, _) {
                return ValueListenableBuilder<Set<String>>(
                  valueListenable: MovieRepository.instance.watchlistIds,
                  builder: (context, _, __) {
                    return TabBarView(
                      controller: _tabController,
                      children: List.generate(4, (tabIndex) {
                        final items = _filterList(movies, tabIndex);

                        if (items.isEmpty) {
                          return Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.movie_outlined,
                                    color: skin.textMuted, size: 44),
                                const SizedBox(height: LifeTokens.s12),
                                Text(
                                  _searchFilter.isNotEmpty
                                      ? 'No movies matching "$_searchFilter"'
                                      : 'No movies in this list',
                                  style: TextStyle(
                                    color: skin.fg,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: LifeTokens.s8),
                                FilledButton.icon(
                                  icon: const Icon(Icons.add_rounded, size: 18),
                                  label: const Text('Search & Add from TMDb'),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: skin.accent,
                                    foregroundColor:
                                        LifeTokens.contrastOn(skin.accent),
                                  ),
                                  onPressed: () =>
                                      MovieSearchDialog.show(context),
                                ),
                              ],
                            ),
                          );
                        }

                        return Padding(
                          padding: const EdgeInsets.all(LifeTokens.s12),
                          child: GridView.builder(
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 200,
                              childAspectRatio: 0.62,
                              crossAxisSpacing: 12,
                              mainAxisSpacing: 12,
                            ),
                            itemCount: items.length,
                            itemBuilder: (context, index) =>
                                _MovieCard(movie: items[index]),
                          ),
                        );
                      }),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _MovieCard extends StatelessWidget {
  const _MovieCard({required this.movie});

  final Movie movie;

  Color _getStatusColor(String status, AppSkin skin) {
    switch (status.toUpperCase()) {
      case 'WATCHED':
        return skin.green;
      case 'DOWNLOADING':
        return skin.yellow;
      case 'AVAILABLE':
      default:
        return skin.blue;
    }
  }

  @override
  Widget build(BuildContext context) {
    final skin = context.skin;
    final statusColor = _getStatusColor(movie.status, skin);
    final isInWatchlist = MovieRepository.instance.isInWatchlist(movie.id);

    return InkWell(
      borderRadius: BorderRadius.circular(LifeTokens.r16),
      onTap: () => MovieDetailSheet.show(context, movie),
      child: Container(
        decoration: BoxDecoration(
          color: skin.bg1,
          borderRadius: BorderRadius.circular(LifeTokens.r16),
          border: Border.all(color: skin.fg.withValues(alpha: 0.06)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.28),
              blurRadius: 10,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  movie.posterUrl.isNotEmpty
                      ? Image.network(
                          movie.posterUrl,
                          fit: BoxFit.cover,
                          cacheWidth: 360,
                          errorBuilder: (_, __, ___) => Container(
                            color: skin.bg2,
                            child: Center(
                              child: Icon(Icons.movie_rounded,
                                  size: 44, color: skin.textMuted),
                            ),
                          ),
                        )
                      : Container(
                          color: skin.bg2,
                          child: Center(
                            child: Icon(Icons.movie_rounded,
                                size: 44, color: skin.textMuted),
                          ),
                        ),
                  if (movie.tmdbRating > 0)
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 3),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                              color: skin.yellow.withValues(alpha: 0.4)),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.star_rounded,
                                color: skin.yellow, size: 13),
                            const SizedBox(width: 3),
                            Text(
                              movie.tmdbRating.toStringAsFixed(1),
                              style: TextStyle(
                                color: skin.yellow,
                                fontSize: 10.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (isInWatchlist)
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(Icons.bookmark_rounded,
                            color: skin.accent, size: 16),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    movie.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: skin.fg,
                      fontWeight: FontWeight.bold,
                      fontSize: 13.5,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        movie.year.isNotEmpty ? movie.year : 'Movie',
                        style: TextStyle(
                          color: skin.textMuted,
                          fontSize: 11.5,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: statusColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          movie.status.toUpperCase(),
                          style: TextStyle(
                            color: statusColor,
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
