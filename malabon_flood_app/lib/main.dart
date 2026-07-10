import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/gestures.dart'; 
import 'package:flutter/services.dart'; 
import 'dart:async'; 

// ==========================================
// BARANGAY COLOR MAPPING
// ==========================================
const Map<String, Color> barangayColorsMap = {
  "Acacia": Color(0xFFFF4081), "Baritan": Color(0xFF7C4DFF), "Bayan-bayanan": Color(0xFF536DFE),
  "Catmon": Color(0xFF448AFF), "Concepcion": Color(0xFF00BCD4), "Dampalit": Color(0xFF009688),
  "Flores": Color(0xFF4CAF50), "Hulong Duhat": Color(0xFF8BC34A), "Ibaba": Color(0xFFCDDC39),
  "Longos": Color(0xFFFFEB3B), "Maysilo": Color(0xFFFFC107), "Muzon": Color(0xFFFF9800),
  "Niugan": Color(0xFFFF5722), "Panghulo": Color(0xFF795548), "Potrero": Color(0xFF9E9E9E),
  "San Agustin": Color(0xFF607D8B), "Santolan": Color(0xFFE91E63), "Tañong": Color(0xFF9C27B0),
  "Tinajeros": Color(0xFF3F51B5), "Tonsuya": Color(0xFF00BCD4), "Tugatog": Color(0xFF827717),
};

// ==========================================
// DATA MODELS & MATH UTILS
// ==========================================
class StreetFeature {
  final List<LatLng> points;
  final Map<String, dynamic> data;
  StreetFeature(this.points, this.data);
}

class ParsedMapData {
  final List<Polyline> baseLines;
  final List<StreetFeature> features;
  ParsedMapData(this.baseLines, this.features);
}

class BarangayBoundary {
  final String name;
  final LatLng centroid;
  final List<List<LatLng>> polygons;

  BarangayBoundary({
    required this.name,
    required this.centroid,
    required this.polygons,
  });
}

bool isPointInPolygon(LatLng point, List<LatLng> polygon) {
  bool isInside = false;
  int j = polygon.length - 1;
  
  for (int i = 0; i < polygon.length; i++) {
    if ((polygon[i].longitude > point.longitude) != (polygon[j].longitude > point.longitude) &&
        point.latitude < (polygon[j].latitude - polygon[i].latitude) * (point.longitude - polygon[i].longitude) / 
        (polygon[j].longitude - polygon[i].longitude) + polygon[i].latitude) {
      isInside = !isInside;
    }
    j = i;
  }
  return isInside;
}

void main() {
  runApp(const MalabonFloodApp());
}

class MalabonFloodApp extends StatelessWidget {
  const MalabonFloodApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Malabon Flood AI',
      theme: ThemeData(
        primarySwatch: Colors.blueGrey,
        useMaterial3: true,
      ),
      home: const FloodMapScreen(),
      debugShowCheckedModeBanner: false,
    );
  }
}

class FloodMapScreen extends StatefulWidget {
  const FloodMapScreen({Key? key}) : super(key: key);

  @override
  State<FloodMapScreen> createState() => _FloodMapScreenState();
}

class _FloodMapScreenState extends State<FloodMapScreen> {
  // --- UI & Map Controls ---
  double rainfall = 0.0;
  double durationHours = 12.0; 
  double elapsedHours = 0.0; 

  final TextEditingController _rainController = TextEditingController(text: "0");
  final TextEditingController _durationController = TextEditingController(text: "12");

  final MapController _mapController = MapController();
  final ScrollController _legendScrollController = ScrollController(); 
  
  // --- Interactive States ---
  bool _isPanelVisible = true;
  bool _is3DView = false; 
  bool _isPanOnly = false; 
  bool _showBarangayLabels = false; 
  bool _isBarangayLegendExpanded = false; 

  // --- Hover States & Timers ---
  StreetFeature? _hoveredFeature;
  LatLng? _hoveredPoint;
  String? _hoveredBarangayName;
  Timer? _hoverTimer; 
  Timer? _debounceTimer; 
  Timer? _sliderDebounce; 
  bool _isHoverLoading = false;

  // --- Live Telemetry Data from Backend ---
  double liveTideLevel = 0.0;
  double liveRiverLevel = 0.0;

  // --- Map State ---
  bool isLoading = false;
  bool showHazards = false; 
  
  List<Polyline> blackBaseLines = [];
  List<Polyline> coloredHazardLines = [];
  List<StreetFeature> interactiveFeatures = []; 
  List<BarangayBoundary> barangayBoundaries = [];

  final String floodApiUrl = "http://127.0.0.1:8000/predict_flood_map"; 
  final String boundaryApiUrl = "http://127.0.0.1:8000/api/barangay_boundaries"; 

  final FocusNode _focusNode = FocusNode();

  @override
  void initState() {
    super.initState();
    fetchFloodPrediction(isInitialLoad: true);
    fetchBoundaries();
  }

  @override
  void dispose() {
    _hoverTimer?.cancel();
    _debounceTimer?.cancel(); 
    _sliderDebounce?.cancel();
    _legendScrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> fetchBoundaries() async {
    try {
      final response = await http.get(Uri.parse(boundaryApiUrl));
      
      if (response.statusCode == 200) {
        final List<dynamic> data = jsonDecode(response.body);
        List<BarangayBoundary> loadedBoundaries = [];

        for (var item in data) {
          final geom = jsonDecode(item['geometry']);
          List<List<LatLng>> multiPolygons = [];

          if (geom['type'] == 'MultiPolygon') {
            for (var polygon in geom['coordinates']) {
              for (var ring in polygon) {
                List<LatLng> pts = [];
                for (var coord in ring) {
                  pts.add(LatLng(coord[1], coord[0]));
                }
                multiPolygons.add(pts);
              }
            }
          }

          loadedBoundaries.add(BarangayBoundary(
            name: item['barangay_name'] ?? item['name'], 
            centroid: LatLng(item['center_lat'], item['center_lng']),
            polygons: multiPolygons,
          ));
        }

        if (mounted) {
          setState(() {
            barangayBoundaries = loadedBoundaries;
          });
        }
      }
    } catch (e) {
      print("Failed to load barangay boundaries: $e");
    }
  }

  Future<void> fetchFloodPrediction({bool isInitialLoad = false}) async {
    setState(() => isLoading = true);

    try {
      final response = await http.post(
        Uri.parse(floodApiUrl),
        headers: {"Content-Type": "application/json"},
        body: jsonEncode({
          "rainfall_mm": rainfall,
          "duration_hours": durationHours, 
          "elapsed_hours": elapsedHours,
        }), 
      );

      if (response.statusCode == 200) {
        final parsed = jsonDecode(response.body);
        final telemetry = parsed['telemetry'];
        
        final parsedData = await compute(parseGeoJsonData, response.body);
        
        setState(() {
          blackBaseLines = parsedData.baseLines;
          interactiveFeatures = parsedData.features; 
          
          liveTideLevel = (telemetry['live_tide_mm'] as num?)?.toDouble() ?? 0.0;
          liveRiverLevel = (telemetry['live_river_m'] as num?)?.toDouble() ?? 0.0;

          showHazards = !isInitialLoad;
        });

        if (showHazards) {
          _rebuildHazardLines();
        }
      } else {
        _showError("Server Error: ${response.statusCode}");
      }
    } catch (e) {
      _showError("Failed to connect to AI Brain: $e");
    } finally {
      setState(() => isLoading = false);
    }
  }

  void _rebuildHazardLines() {
    List<Polyline> newLines = [];
    for (var feature in interactiveFeatures) {
      int currentHazard = feature.data['final_hazard_level'] ?? 0;

      Color hazardColor;
      if (currentHazard == 2) hazardColor = Colors.redAccent;
      else if (currentHazard == 1) hazardColor = Colors.orangeAccent;
      else hazardColor = Colors.greenAccent;

      newLines.add(Polyline(
        points: feature.points,
        color: hazardColor,
        strokeWidth: 1.5, 
      ));
    }
    setState(() {
      coloredHazardLines = newLines;
    });
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: Colors.red,
    ));
  }

  Future<void> _fetchHoverName(StreetFeature feature, LatLng point) async {
    if (feature.data['street_name'] != null) return; 

    setState(() => _isHoverLoading = true);

    try {
      final url = Uri.parse("https://nominatim.openstreetmap.org/reverse?lat=${point.latitude}&lon=${point.longitude}&format=jsonv2");
      final response = await http.get(url, headers: {'User-Agent': 'MalabonFloodApp/1.0'});
      
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        String? fetchedName;
        
        if (data['address'] != null) {
          fetchedName = data['name'] ?? data['address']['road'] ?? "Unknown Road";
        }

        if (fetchedName != null && mounted) {
          setState(() {
            feature.data['street_name'] = fetchedName; 
          });
        }
      }
    } catch (e) {
      print("Hover Geocoding failed: $e");
    } finally {
      if (mounted) setState(() => _isHoverLoading = false);
    }
  }

  void _handleMapHover(PointerHoverEvent event, LatLng point) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 40), () {
      
      // =======================================================
      // 1. Detect Barangay Boundary Hover & Auto-Scroll Legend
      // =======================================================
      String? foundBarangay;
      if (_showBarangayLabels) {
        for (var boundary in barangayBoundaries) {
          for (var polygon in boundary.polygons) {
            if (isPointInPolygon(point, polygon)) {
              foundBarangay = boundary.name;
              break;
            }
          }
          if (foundBarangay != null) break;
        }
      }

      if (_hoveredBarangayName != foundBarangay) {
        setState(() => _hoveredBarangayName = foundBarangay);

        // --- Auto-Scroll Logic ---
        if (foundBarangay != null && _isBarangayLegendExpanded && _legendScrollController.hasClients) {
          final keys = barangayColorsMap.keys.toList();
          int index = keys.indexWhere((k) => k.toLowerCase() == foundBarangay!.toLowerCase());
          
          if (index != -1) {
            double targetOffset = (index * 32.0) - 120.0 + 16.0; 
            if (targetOffset < 0) targetOffset = 0;
            
            double maxScroll = _legendScrollController.position.maxScrollExtent;
            if (targetOffset > maxScroll) targetOffset = maxScroll;

            _legendScrollController.animateTo(
              targetOffset, 
              duration: const Duration(milliseconds: 300), 
              curve: Curves.easeOutCubic,
            );
          }
        }
      }

      // =======================================================
      // 2. Detect Street Segment Hover
      // =======================================================
      if (!showHazards || interactiveFeatures.isEmpty) {
        if (_hoveredFeature != null) {
          setState(() {
            _hoveredFeature = null;
            _hoveredPoint = null;
          });
        }
        return; 
      }

      StreetFeature? closestFeature;
      double minDistance = double.infinity;
      const Distance distanceCalc = Distance();

      for (var feature in interactiveFeatures) {
        for (var p in feature.points) {
          final d = distanceCalc.as(LengthUnit.Meter, point, p);
          if (d < minDistance) {
            minDistance = d;
            closestFeature = feature;
          }
        }
      }

      if (minDistance < 40.0 && closestFeature != null) {
        if (_hoveredFeature != closestFeature) {
          _hoverTimer?.cancel(); 
          
          setState(() {
            _hoveredFeature = closestFeature;
            _hoveredPoint = point;
            _isHoverLoading = false;
          });

          if (closestFeature.data['street_name'] == null) {
            _hoverTimer = Timer(const Duration(milliseconds: 600), () {
              _fetchHoverName(closestFeature!, point);
            });
          }
        } 
        else if (_hoveredFeature != null && _hoveredPoint != point) {
          setState(() => _hoveredPoint = point); 
        }
      } else {
        if (_hoveredFeature != null) {
          _hoverTimer?.cancel();
          setState(() {
            _hoveredFeature = null;
            _hoveredPoint = null;
          });
        }
      }
    });
  }

  void _handleMapTap(TapPosition tapPosition, LatLng point) async {
    if (!showHazards || interactiveFeatures.isEmpty) return;

    StreetFeature? closestFeature;
    double minDistance = double.infinity;
    const Distance distanceCalc = Distance();

    for (var feature in interactiveFeatures) {
      for (var p in feature.points) {
        final d = distanceCalc.as(LengthUnit.Meter, point, p);
        if (d < minDistance) {
          minDistance = d;
          closestFeature = feature;
        }
      }
    }

    if (minDistance < 50.0 && closestFeature != null) {
      if (closestFeature.data['street_name'] == null) {
        setState(() => isLoading = true);
        await _fetchHoverName(closestFeature!, point);
        setState(() => isLoading = false);
      }

      showModalBottomSheet(
        context: context,
        backgroundColor: Colors.transparent, 
        isScrollControlled: true,
        builder: (context) => RiskDetailsPanel(streetData: closestFeature!.data),
      );
    }
  }

  String _formatLocationString(Map<String, dynamic> data, bool isFetching) {
    if (isFetching) return "Locating Data...";

    String rawStreet = data['street_name'] ?? "Segment #${data['street_id']}";
    String rawBrgy = data['barangay'] ?? ""; 

    if (rawBrgy.isEmpty) return rawStreet;

    if (rawBrgy.toLowerCase().startsWith('brgy') || rawBrgy.toLowerCase().startsWith('barangay')) {
      return "$rawStreet, $rawBrgy";
    } else {
      return "$rawStreet, Brgy $rawBrgy";
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      focusNode: _focusNode,
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent && 
           (event.logicalKey == LogicalKeyboardKey.enter || event.logicalKey == LogicalKeyboardKey.numpadEnter)) {
          if (!isLoading) fetchFloodPrediction(isInitialLoad: false);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Scaffold(
        backgroundColor: Colors.black, 
        body: Stack(
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 500),
              curve: Curves.easeInOut,
              transformAlignment: Alignment.center,
              transform: _is3DView 
                ? (Matrix4.identity()..setEntry(3, 2, 0.0015)..rotateX(-0.85)..scale(1.9))
                : Matrix4.identity(),
              child: FlutterMap(
                mapController: _mapController,
                options: MapOptions(
                  initialCenter: const LatLng(14.6681, 120.9593),
                  initialZoom: 13.5, 
                  minZoom: 10.0,
                  maxZoom: 25.0, 
                  onTap: _handleMapTap, 
                  onPointerHover: _handleMapHover, 
                  interactionOptions: InteractionOptions(
                    flags: _isPanOnly ? InteractiveFlag.drag : InteractiveFlag.all,
                  ),
                ),
                children: [
                  TileLayer(
                    urlTemplate: 'https://{s}.basemaps.cartocdn.com/dark_all/{z}/{x}/{y}{r}.png',
                    subdomains: const ['a', 'b', 'c', 'd'],
                    userAgentPackageName: 'com.malabon.floodai',
                  ),

                  // 1. Render Exact Barangay Polygons
                  if (_showBarangayLabels && barangayBoundaries.isNotEmpty)
                    PolygonLayer(
                      polygons: barangayBoundaries.expand((boundary) {
                        bool isHovered = _hoveredBarangayName == boundary.name;
                        Color baseColor = barangayColorsMap[boundary.name] ?? Colors.cyanAccent;
                        
                        return boundary.polygons.map((polyPts) {
                          return Polygon(
                            points: polyPts,
                            color: isHovered ? baseColor.withOpacity(0.45) : baseColor.withOpacity(0.12),
                            borderColor: isHovered ? baseColor : baseColor.withOpacity(0.3),
                            borderStrokeWidth: isHovered ? 3.0 : 1.0,
                          );
                        });
                      }).toList(),
                    ),
                  
                  // 2. Render Street Baselines
                  PolylineLayer(
                    polylines: blackBaseLines.map((line) => Polyline(
                      points: line.points,
                      color: Colors.white12,
                      strokeWidth: 0.5,
                    )).toList()
                  ),
                  
                  // 3. Render AI Hazard Threat Lines
                  if (showHazards) PolylineLayer(polylines: coloredHazardLines),

                  // 4. Render Dynamic Hover Focus on Street Segments
                  if (_hoveredFeature != null)
                    PolylineLayer(
                      polylines: [
                        Polyline(
                          points: _hoveredFeature!.points,
                          color: barangayColorsMap[_hoveredFeature!.data['barangay']] ?? Colors.cyanAccent,
                          strokeWidth: 2.5, 
                        )
                      ],
                    ),

                  // 5. Render Hovered Street Data Popup
                  if (_hoveredFeature != null && _hoveredPoint != null)
                    MarkerLayer(
                      markers: [
                        Marker(
                          point: _hoveredPoint!,
                          width: 240, 
                          height: 100, 
                          alignment: Alignment.bottomCenter, 
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 300),
                            transformAlignment: Alignment.bottomCenter,
                            transform: _is3DView 
                              ? (Matrix4.identity()..rotateX(0.85)..scale(0.65))  
                              : Matrix4.identity(),
                            child: _buildRichHoverPopup(
                              _hoveredFeature!, 
                              _formatLocationString(_hoveredFeature!.data, _isHoverLoading && _hoveredFeature!.data['street_name'] == null),
                              _isHoverLoading && _hoveredFeature!.data['street_name'] == null
                            ),
                          ),
                        )
                      ],
                    )
                ],
              ),
            ),

            if (isLoading)
              Container(
                color: Colors.black.withOpacity(0.5),
                child: const Center(
                  child: CircularProgressIndicator(color: Colors.cyanAccent),
                ),
              ),

            // 🚨 RIGHT-SIDE TACTICAL COLUMN
            Positioned(
              top: 40,
              right: 24,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  // 1. MAP CONTROLS TAB
                  RepaintBoundary(
                    child: Container(
                      padding: const EdgeInsets.all(4), 
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E2226), 
                        borderRadius: BorderRadius.circular(16), 
                        border: Border.all(color: Colors.white12, width: 1), 
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 4, offset: const Offset(0, 2)), 
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildExpandableTab(
                            icon: Icons.remove, 
                            label: "", 
                            isActive: false, 
                            onTap: () {
                              final z = _mapController.camera.zoom;
                              _mapController.move(_mapController.camera.center, z - 1.0);
                            }
                          ),
                          
                          const SizedBox(width: 4),
                          
                          _buildExpandableTab(
                            icon: Icons.add, 
                            label: "", 
                            isActive: false, 
                            onTap: () {
                              final z = _mapController.camera.zoom;
                              _mapController.move(_mapController.camera.center, z + 1.0);
                            }
                          ),

                          Container(margin: const EdgeInsets.symmetric(horizontal: 4), width: 1.2, height: 24, color: Colors.white12),

                          _buildExpandableTab(
                            icon: Icons.rotate_right, 
                            label: "ROTATE", 
                            isActive: false, 
                            onTap: () {
                              final currentRot = _mapController.camera.rotation;
                              _mapController.rotate(currentRot + 45.0);
                            }
                          ),

                          Container(margin: const EdgeInsets.symmetric(horizontal: 4), width: 1.2, height: 24, color: Colors.white12),

                          _buildExpandableTab(
                            icon: _isPanOnly ? Icons.pan_tool : Icons.touch_app,
                            label: "PAN LOCKED",
                            isActive: _isPanOnly,
                            onTap: () => setState(() => _isPanOnly = !_isPanOnly),
                          ),

                          const SizedBox(width: 4),

                          _buildExpandableTab(
                            icon: Icons.label_outline,
                            label: "BARANGAYS",
                            isActive: _showBarangayLabels,
                            onTap: () => setState(() => _showBarangayLabels = !_showBarangayLabels),
                          ),

                          const SizedBox(width: 4),

                          _buildExpandableTab(
                            icon: _is3DView ? Icons.threed_rotation : Icons.map,
                            label: "3D ACTIVE",
                            isActive: _is3DView,
                            onTap: () => setState(() => _is3DView = !_is3DView),
                          ),

                          Container(margin: const EdgeInsets.symmetric(horizontal: 4), width: 1.2, height: 24, color: Colors.white12),

                          _buildExpandableTab(
                            icon: Icons.restore, 
                            label: "", 
                            isActive: false, 
                            onTap: () {
                              _mapController.move(const LatLng(14.6681, 120.9593), 13.5);
                              _mapController.rotate(0); 
                              setState(() {
                                _is3DView = false;
                                _isPanOnly = false;
                                _showBarangayLabels = false;
                              });
                            }
                          ),
                        ],
                      ),
                    ),
                  ),

                  if (showHazards) ...[
                    const SizedBox(height: 12),
                    // 2. TACTICAL HAZARD LEGEND
                    RepaintBoundary(
                      child: Container(
                        width: 180,
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: const Color(0xFF1E2226).withOpacity(0.9),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: Colors.white12, width: 1.5),
                          boxShadow: [
                            BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 10, offset: const Offset(0, 4)),
                          ],
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              "HAZARD INDEX",
                              style: TextStyle(color: Colors.white54, fontSize: 10, fontWeight: FontWeight.w900, letterSpacing: 1.5),
                            ),
                            const SizedBox(height: 12),
                            _buildLegendItem(Colors.redAccent, "CRITICAL", "Impassable / Severe"),
                            const SizedBox(height: 10),
                            _buildLegendItem(Colors.orangeAccent, "MODERATE", "Gutter to Knee Deep"),
                            const SizedBox(height: 10),
                            _buildLegendItem(Colors.greenAccent, "SAFE", "Clear Infrastructure"),
                          ],
                        ),
                      ),
                    ),
                  ],

                  const SizedBox(height: 12),
                  
                  // 3. ROW: ZONING MAP & TIMELINE SCRUBBER
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ZONING MAP
                      _buildTactileBarangayLegend(),

                      const SizedBox(width: 12),

                      // TIMELINE SCRUBBER
                      RepaintBoundary(
                        child: Container(
                          width: 60,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          decoration: BoxDecoration(
                            color: const Color(0xFF1E2226).withOpacity(0.9),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.cyanAccent.withOpacity(0.5), width: 1.5),
                            boxShadow: [
                              BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 10, offset: const Offset(0, 4)),
                            ],
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.history_toggle_off, color: Colors.cyanAccent, size: 20),
                              const SizedBox(height: 8),
                              Text("+24H", style: TextStyle(color: elapsedHours == 24 ? Colors.white : Colors.white54, fontWeight: FontWeight.bold, fontSize: 11)),
                              const SizedBox(height: 8),
                              SizedBox(
                                height: 140, 
                                child: RotatedBox(
                                  quarterTurns: 3, 
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      activeTrackColor: Colors.cyanAccent,
                                      inactiveTrackColor: Colors.white12,
                                      thumbColor: Colors.white,
                                      tickMarkShape: const RoundSliderTickMarkShape(tickMarkRadius: 4.0),
                                      activeTickMarkColor: Colors.cyanAccent,
                                      inactiveTickMarkColor: Colors.white54,
                                    ),
                                    child: Slider(
                                      value: elapsedHours,
                                      min: 0,
                                      max: 24.0,
                                      divisions: 24,
                                      onChanged: (val) {
                                        setState(() {
                                          elapsedHours = val;
                                        });
                                        if (_sliderDebounce?.isActive ?? false) _sliderDebounce!.cancel();
                                        _sliderDebounce = Timer(const Duration(milliseconds: 300), () {
                                          if (showHazards) fetchFloodPrediction(isInitialLoad: false);
                                        });
                                      },
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text("NOW", style: TextStyle(color: elapsedHours == 0 ? Colors.white : Colors.white54, fontWeight: FontWeight.bold, fontSize: 11)),
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                                decoration: BoxDecoration(
                                  color: Colors.cyanAccent.withOpacity(0.15),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  "+${elapsedHours.toInt()} HRS", 
                                  style: const TextStyle(color: Colors.cyanAccent, fontSize: 9, fontWeight: FontWeight.w900)
                                ),
                              )
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // 🚨 LEFT SIDE: TELEMETRY PANEL
            AnimatedPositioned(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              left: _isPanelVisible ? 0 : -360.0, 
              top: 0,
              bottom: 0,
              child: Row(
                children: [
                  Container(
                    width: 360,
                    height: double.infinity, 
                    alignment: Alignment.center,
                    padding: const EdgeInsets.only(left: 24), 
                    child: Container(
                      padding: const EdgeInsets.all(24.0),
                      decoration: BoxDecoration(
                        color: const Color(0xFF2C3136),
                        borderRadius: const BorderRadius.horizontal(right: Radius.circular(20.0)),
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.4), offset: const Offset(5, 0), blurRadius: 15),
                          BoxShadow(color: Colors.white.withOpacity(0.05), offset: const Offset(-2, -2), blurRadius: 4),
                        ],
                        border: Border.all(color: Colors.white12, width: 1.5),
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [Color(0xFF363C42), Color(0xFF22262A)],
                        ),
                      ),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.satellite_alt, color: Colors.cyan[400], size: 20),
                                const SizedBox(width: 10),
                                const Text(
                                  "TELEMETRY UPLINK", 
                                  style: TextStyle(
                                    color: Colors.white, 
                                    fontWeight: FontWeight.w900, 
                                    letterSpacing: 1.5,
                                    shadows: [Shadow(color: Colors.black, blurRadius: 2, offset: Offset(1, 1))]
                                  )
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            
                            // --- SLIDER 1: RAINFALL INTENSITY ---
                            const Text("ATMOSPHERIC RAINFALL (mm/hr)", style: TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.bold)),
                            const SizedBox(height: 5),
                            Row(
                              children: [
                                InkWell(
                                  onTap: () {
                                    setState(() {
                                      rainfall = (rainfall - 5.0).clamp(0.0, 300.0);
                                      _rainController.text = rainfall.toStringAsFixed(0);
                                    });
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(6)),
                                    child: const Icon(Icons.remove, color: Colors.cyanAccent, size: 16),
                                  ),
                                ),
                                Expanded(
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 6.0,
                                      activeTrackColor: Colors.cyanAccent,
                                      inactiveTrackColor: Colors.black26,
                                      thumbColor: Colors.white,
                                      overlayColor: Colors.cyanAccent.withOpacity(0.2),
                                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10.0),
                                    ),
                                    child: Slider(
                                      value: rainfall,
                                      min: 0.0,
                                      max: 300.0,
                                      onChanged: (val) {
                                        setState(() {
                                          rainfall = val;
                                          _rainController.text = val.toStringAsFixed(0);
                                        });
                                      },
                                    ),
                                  ),
                                ),
                                InkWell(
                                  onTap: () {
                                    setState(() {
                                      rainfall = (rainfall + 5.0).clamp(0.0, 300.0);
                                      _rainController.text = rainfall.toStringAsFixed(0);
                                    });
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(6)),
                                    child: const Icon(Icons.add, color: Colors.cyanAccent, size: 16),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Container(
                                  width: 65,
                                  height: 38,
                                  padding: const EdgeInsets.symmetric(horizontal: 8),
                                  decoration: BoxDecoration(
                                    color: Colors.black,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: Colors.white12),
                                    boxShadow: const [
                                      BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(1, 1)),
                                    ]
                                  ),
                                  child: TextField(
                                    controller: _rainController,
                                    keyboardType: TextInputType.number,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.cyanAccent, fontFamily: 'monospace', fontSize: 16),
                                    decoration: const InputDecoration(
                                      border: InputBorder.none,
                                      contentPadding: EdgeInsets.only(bottom: 12),
                                    ),
                                    onSubmitted: (val) {
                                      double? parsed = double.tryParse(val);
                                      if (parsed != null && parsed >= 0.0 && parsed <= 300.0) {
                                        setState(() => rainfall = parsed); 
                                      } else {
                                        _rainController.text = rainfall.toStringAsFixed(0); 
                                      }
                                      if(showHazards) fetchFloodPrediction(isInitialLoad: false); 
                                    },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),

                            // --- SLIDER 2: STORM DURATION ---
                            const Text("STORM DURATION (Hours)", style: TextStyle(color: Colors.white54, fontSize: 11, fontWeight: FontWeight.bold)),
                            const SizedBox(height: 5),
                            Row(
                              children: [
                                InkWell(
                                  onTap: () {
                                    setState(() {
                                      durationHours = (durationHours - 1.0).clamp(0.0, 48.0);
                                      _durationController.text = durationHours.toStringAsFixed(0);
                                    });
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(6)),
                                    child: const Icon(Icons.remove, color: Colors.tealAccent, size: 16),
                                  ),
                                ),
                                Expanded(
                                  child: SliderTheme(
                                    data: SliderTheme.of(context).copyWith(
                                      trackHeight: 6.0,
                                      activeTrackColor: Colors.tealAccent,
                                      inactiveTrackColor: Colors.black26,
                                      thumbColor: Colors.white,
                                      overlayColor: Colors.tealAccent.withOpacity(0.2),
                                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 10.0),
                                    ),
                                    child: Slider(
                                      value: durationHours,
                                      min: 0.0,
                                      max: 48.0,
                                      onChanged: (val) {
                                        setState(() {
                                          durationHours = val;
                                          _durationController.text = val.toStringAsFixed(0);
                                        });
                                      },
                                    ),
                                  ),
                                ),
                                InkWell(
                                  onTap: () {
                                    setState(() {
                                      durationHours = (durationHours + 1.0).clamp(0.0, 48.0);
                                      _durationController.text = durationHours.toStringAsFixed(0);
                                    });
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.all(4),
                                    decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(6)),
                                    child: const Icon(Icons.add, color: Colors.tealAccent, size: 16),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Container(
                                  width: 65,
                                  height: 38,
                                  padding: const EdgeInsets.symmetric(horizontal: 8),
                                  decoration: BoxDecoration(
                                    color: Colors.black,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: Colors.white12),
                                    boxShadow: const [
                                      BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(1, 1)),
                                    ]
                                  ),
                                  child: TextField(
                                    controller: _durationController,
                                    keyboardType: TextInputType.number,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.tealAccent, fontFamily: 'monospace', fontSize: 16),
                                    decoration: const InputDecoration(
                                      border: InputBorder.none,
                                      contentPadding: EdgeInsets.only(bottom: 12),
                                    ),
                                    onSubmitted: (val) {
                                      double? parsed = double.tryParse(val);
                                      if (parsed != null && parsed >= 0.0 && parsed <= 48.0) {
                                        setState(() => durationHours = parsed); 
                                      } else {
                                        _durationController.text = durationHours.toStringAsFixed(0); 
                                      }
                                      if(showHazards) fetchFloodPrediction(isInitialLoad: false); 
                                    },
                                  ),
                                ),
                              ],
                            ),
                            
                            const SizedBox(height: 24),
                            
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: const Color(0xFF121417), 
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.white12, width: 2),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  _buildLcdStat("TIDE LEVEL", "${liveTideLevel.toStringAsFixed(0)} mm"),
                                  Container(width: 1, height: 40, color: Colors.white12), 
                                  _buildLcdStat("RIVER STAGE", "${liveRiverLevel.toStringAsFixed(2)} m"),
                                ],
                              ),
                            ),

                            const SizedBox(height: 24),

                            InkWell(
                              onTap: isLoading ? null : () => fetchFloodPrediction(isInitialLoad: false),
                              borderRadius: BorderRadius.circular(10),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(vertical: 16),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(10),
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: isLoading 
                                      ? [const Color(0xFF444444), const Color(0xFF222222)]
                                      : [const Color(0xFF007A66), const Color(0xFF004D40)],
                                  ),
                                  boxShadow: [
                                    BoxShadow(color: Colors.black.withOpacity(0.4), offset: const Offset(0, 4), blurRadius: 5),
                                  ],
                                  border: Border.all(color: Colors.white12, width: 1.5),
                                ),
                                child: Center(
                                  child: Text(
                                    "INITIALIZE SCAN", 
                                    style: TextStyle(
                                      color: isLoading ? Colors.white54 : Colors.white, 
                                      fontWeight: FontWeight.w900, 
                                      letterSpacing: 2.0,
                                      shadows: const [Shadow(color: Colors.black87, blurRadius: 2, offset: Offset(0, 1))]
                                    )
                                  ),
                                ),
                              ),
                            )
                          ],
                        ),
                      ),
                    ),
                  ),
                  
                  GestureDetector(
                    onHorizontalDragEnd: (details) {
                      if (details.primaryVelocity! < 0) {
                        setState(() => _isPanelVisible = false);
                      } else if (details.primaryVelocity! > 0) {
                        setState(() => _isPanelVisible = true);
                      }
                    },
                    onTap: () {
                      setState(() => _isPanelVisible = !_isPanelVisible);
                    },
                    child: Container(
                      width: 24,
                      height: 80,
                      decoration: BoxDecoration(
                        color: const Color(0xFF1E2226),
                        borderRadius: const BorderRadius.horizontal(right: Radius.circular(8)),
                        border: Border.all(color: Colors.white12, width: 1.5),
                        boxShadow: [
                          BoxShadow(color: Colors.black.withOpacity(0.3), blurRadius: 6, offset: const Offset(3, 0))
                        ]
                      ),
                      child: Center(
                        child: Icon(
                          _isPanelVisible ? Icons.drag_indicator : Icons.chevron_right, 
                          color: Colors.cyanAccent, 
                          size: 18
                        ),
                      ),
                    ),
                  )
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // =========================================================
  // ZONING MAP LEGEND
  // =========================================================
  Widget _buildTactileBarangayLegend() {
    return RepaintBoundary(
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        width: 220, 
        decoration: BoxDecoration(
          color: const Color(0xFF1E2226).withOpacity(0.95),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: _hoveredBarangayName != null 
                ? (barangayColorsMap[_hoveredBarangayName] ?? Colors.white12) 
                : Colors.white12, 
            width: 1.5
          ),
          boxShadow: [
            BoxShadow(
              color: _hoveredBarangayName != null 
                  ? (barangayColorsMap[_hoveredBarangayName]?.withOpacity(0.3) ?? Colors.black26) 
                  : Colors.black.withOpacity(0.2), 
              blurRadius: 10, 
              offset: const Offset(0, 4)
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => setState(() => _isBarangayLegendExpanded = !_isBarangayLegendExpanded),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  decoration: BoxDecoration(
                    borderRadius: _isBarangayLegendExpanded
                        ? const BorderRadius.vertical(top: Radius.circular(14))
                        : BorderRadius.circular(14),
                    gradient: LinearGradient(
                      begin: Alignment.topLeft, 
                      end: Alignment.bottomRight, 
                      colors: _hoveredBarangayName != null 
                          ? [
                              (barangayColorsMap[_hoveredBarangayName]?.withOpacity(0.2) ?? const Color(0xFF363C42)), 
                              const Color(0xFF22262A)
                            ] 
                          : const [Color(0xFF363C42), Color(0xFF22262A)]
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          _hoveredBarangayName?.toUpperCase() ?? "ZONING MAP",
                          style: TextStyle(
                            color: _hoveredBarangayName != null 
                                ? Colors.white
                                : Colors.white54, 
                            fontSize: 11, 
                            fontWeight: FontWeight.w900, 
                            letterSpacing: 1.2
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Icon(
                        _isBarangayLegendExpanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                        color: _hoveredBarangayName != null 
                            ? (barangayColorsMap[_hoveredBarangayName] ?? Colors.cyanAccent)
                            : Colors.cyanAccent,
                        size: 18,
                      )
                    ],
                  ),
                ),
              ),
            ),
            AnimatedSize(
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              child: _isBarangayLegendExpanded
                  ? Container(
                      height: 240, 
                      padding: const EdgeInsets.only(left: 12, right: 8, top: 12, bottom: 12),
                      decoration: const BoxDecoration(
                        color: Color(0xFF2C3136), 
                        borderRadius: BorderRadius.vertical(bottom: Radius.circular(14)),
                        border: Border(top: BorderSide(color: Colors.white12, width: 2)),
                      ),
                      child: RawScrollbar(
                        thumbColor: Colors.cyanAccent.withOpacity(0.4),
                        radius: const Radius.circular(4),
                        thickness: 3,
                        controller: _legendScrollController,
                        child: SingleChildScrollView(
                          controller: _legendScrollController,
                          child: Column(
                            children: barangayColorsMap.entries.map((entry) {
                              bool isHighlighted = _hoveredBarangayName?.toLowerCase() == entry.key.toLowerCase();
                              
                              return SizedBox(
                                height: 32.0, 
                                child: MouseRegion(
                                  onEnter: (_) => setState(() {
                                    _hoveredBarangayName = entry.key;
                                    _showBarangayLabels = true; 
                                  }),
                                  onExit: (_) => setState(() => _hoveredBarangayName = null),
                                  cursor: SystemMouseCursors.click,
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    margin: const EdgeInsets.only(bottom: 4.0),
                                    padding: const EdgeInsets.symmetric(horizontal: 8.0, vertical: 6.0),
                                    decoration: BoxDecoration(
                                      color: isHighlighted ? entry.value.withOpacity(0.15) : Colors.transparent,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(
                                        color: isHighlighted ? entry.value.withOpacity(0.5) : Colors.transparent, 
                                        width: 1
                                      )
                                    ),
                                    child: Row(
                                      children: [
                                        Container(
                                          width: isHighlighted ? 12 : 10,
                                          height: isHighlighted ? 12 : 10,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            gradient: RadialGradient(
                                              colors: [entry.value, entry.value.withOpacity(0.4)],
                                            ),
                                            boxShadow: isHighlighted ? [
                                              BoxShadow(color: entry.value, blurRadius: 6, offset: const Offset(0, 0))
                                            ] : [],
                                            border: Border.all(color: Colors.white, width: isHighlighted ? 1.5 : 0.5),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Expanded(
                                          child: Text(
                                            entry.key.toUpperCase(),
                                            style: TextStyle(
                                              color: isHighlighted ? Colors.white : Colors.white54, 
                                              fontSize: isHighlighted ? 10 : 9, 
                                              fontWeight: isHighlighted ? FontWeight.w900 : FontWeight.bold, 
                                              letterSpacing: 0.5
                                            ),
                                          ),
                                        )
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            )
          ],
        ),
      ),
    );
  }

  Widget _buildExpandableTab({
    required IconData icon,
    required String label,
    required bool isActive,
    required VoidCallback onTap,
  }) {
    return StatefulBuilder(
      builder: (context, setState) {
        bool isHovered = false;
        return MouseRegion(
          onEnter: (_) => setState(() => isHovered = true),
          onExit: (_) => setState(() => isHovered = false),
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 300), 
              curve: Curves.easeOutQuart, 
              padding: EdgeInsets.symmetric(
                horizontal: isActive && label.isNotEmpty ? 16.0 : 8.0, 
                vertical: 8.0
              ),
              decoration: BoxDecoration(
                color: isActive 
                    ? Colors.cyanAccent.withOpacity(isHovered ? 0.2 : 0.1) 
                    : (isHovered ? Colors.white.withOpacity(0.05) : Colors.transparent),
                borderRadius: BorderRadius.circular(12), 
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon, 
                    color: isActive ? Colors.cyanAccent : (isHovered ? Colors.white : Colors.white60), 
                    size: 20
                  ),
                  
                  AnimatedSize(
                    duration: const Duration(milliseconds: 600),
                    curve: Curves.easeOutQuart,
                    alignment: Alignment.centerLeft,
                    child: isActive && label.isNotEmpty
                        ? Padding(
                            padding: const EdgeInsets.only(left: 8.0), 
                            child: Text(
                              label,
                              style: TextStyle(
                                color: isHovered ? Colors.white : Colors.cyanAccent,
                                fontWeight: FontWeight.w500, 
                                fontSize: 14, 
                              ),
                              maxLines: 1,
                            ),
                          )
                        : const SizedBox.shrink(), 
                  )
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildRichHoverPopup(StreetFeature feature, String locationText, bool isFetching) {
    double rainRisk = (feature.data['rain_risk_pct'] as num?)?.toDouble() ?? 0.0;
    double tideRisk = (feature.data['tide_risk_pct'] as num?)?.toDouble() ?? 0.0;
    double riverRisk = (feature.data['river_risk_pct'] as num?)?.toDouble() ?? 0.0;

    int currentHazard = feature.data['final_hazard_level'] ?? 0;
    Color statusColor = currentHazard == 2 ? Colors.redAccent : (currentHazard == 1 ? Colors.orangeAccent : Colors.greenAccent);

    return GestureDetector(
      onTap: () {
        showModalBottomSheet(
          context: context,
          backgroundColor: Colors.transparent, 
          isScrollControlled: true,
          builder: (context) => RiskDetailsPanel(streetData: feature.data),
        );
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Container(
          width: 240, 
          decoration: BoxDecoration(
            color: const Color(0xFF2C3136).withOpacity(0.95),
            borderRadius: BorderRadius.circular(10), 
            border: Border.all(color: statusColor.withOpacity(0.5), width: 1.5),
            boxShadow: [
              BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 10, offset: const Offset(0, 4)),
            ]
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 12, right: 12, top: 10, bottom: 8),
                child: Row(
                  children: [
                    if (isFetching) 
                      const SizedBox(width: 12, height: 12, child: CircularProgressIndicator(color: Colors.cyanAccent, strokeWidth: 2))
                    else
                      Icon(Icons.location_on, color: statusColor, size: 14),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        locationText, 
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),

              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(
                  children: [
                    _buildMiniGraph("RAIN", rainRisk, Colors.cyanAccent[400]!),
                    const SizedBox(width: 8),
                    _buildMiniGraph("TIDE", tideRisk, Colors.tealAccent[400]!),
                    const SizedBox(width: 8),
                    _buildMiniGraph("RVR", riverRisk, Colors.amberAccent[400]!),
                  ],
                ),
              ),
              
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.symmetric(vertical: 4),
                decoration: BoxDecoration(
                  color: statusColor.withOpacity(0.15),
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(8)),
                  border: Border(top: BorderSide(color: statusColor.withOpacity(0.3))),
                ),
                child: Center(
                  child: Text(
                    "CLICK FOR FULL ANALYSIS",
                    style: TextStyle(color: statusColor, fontSize: 8, fontWeight: FontWeight.w900, letterSpacing: 0.5),
                  ),
                ),
              )
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMiniGraph(String label, double percent, Color color) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 8, color: Colors.white54, fontWeight: FontWeight.bold)),
          const SizedBox(height: 2),
          Container(
            height: 4,
            width: double.infinity,
            decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(2)),
            child: FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: percent / 100.0,
              child: Container(
                decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2)),
              ),
            ),
          )
        ],
      ),
    );
  }

  Widget _buildLcdStat(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 10, color: Colors.white54, fontWeight: FontWeight.bold, letterSpacing: 1.0)),
        const SizedBox(height: 4),
        Text(
          value, 
          style: const TextStyle(
            fontSize: 20, 
            fontWeight: FontWeight.bold, 
            color: Color(0xFF00FFCC), 
            fontFamily: 'monospace',
            shadows: [Shadow(color: Color(0xFF00FFCC), blurRadius: 8, offset: Offset(0, 0))]
          )
        ),
      ],
    );
  }

  Widget _buildLegendItem(Color color, String title, String subtitle) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 12,
          height: 12,
          margin: const EdgeInsets.only(top: 2),
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(color: color.withOpacity(0.6), blurRadius: 6, offset: const Offset(0, 0)),
            ],
            border: Border.all(color: Colors.white, width: 1),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.5),
              ),
              Text(
                subtitle,
                style: const TextStyle(color: Colors.white54, fontSize: 9, height: 1.2),
              ),
            ],
          ),
        )
      ],
    );
  }
}

ParsedMapData parseGeoJsonData(String responseBody) {
  final parsed = jsonDecode(responseBody);
  final segments = parsed['street_segments'] as List;

  List<Polyline> baseLines = [];
  List<StreetFeature> features = [];

  for (var seg in segments) {
    final geom = jsonDecode(seg['geometry']);

    List<List<LatLng>> lines = [];
    
    if (geom['type'] == 'LineString') {
      List<LatLng> pts = [];
      for (var coord in geom['coordinates']) {
        pts.add(LatLng(coord[1], coord[0]));
      }
      lines.add(pts);
    } 
    else if (geom['type'] == 'MultiLineString') {
      for (var lineCoords in geom['coordinates']) {
        List<LatLng> pts = [];
        for (var coord in lineCoords) {
          pts.add(LatLng(coord[1], coord[0]));
        }
        lines.add(pts);
      }
    }

    for (var pts in lines) {
      baseLines.add(Polyline(points: pts, color: Colors.transparent, strokeWidth: 1.0));
      features.add(StreetFeature(pts, seg));
    }
  }

  return ParsedMapData(baseLines, features);
}

class RiskDetailsPanel extends StatelessWidget {
  final Map<String, dynamic> streetData;

  const RiskDetailsPanel({Key? key, required this.streetData}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    double rainRisk = (streetData['rain_risk_pct'] as num?)?.toDouble() ?? 0.0;
    double tideRisk = (streetData['tide_risk_pct'] as num?)?.toDouble() ?? 0.0;
    double riverRisk = (streetData['river_risk_pct'] as num?)?.toDouble() ?? 0.0;

    String rawStreet = streetData['street_name'] ?? "Segment #${streetData['street_id']}";
    String rawBrgy = streetData['barangay'] ?? "";
    String displayLocation = rawStreet;
    
    if (rawBrgy.isNotEmpty) {
      if (rawBrgy.toLowerCase().startsWith('brgy') || rawBrgy.toLowerCase().startsWith('barangay')) {
        displayLocation = "$rawStreet, $rawBrgy";
      } else {
        displayLocation = "$rawStreet, Brgy $rawBrgy";
      }
    }

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: const Color(0xFF2C3136), 
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        boxShadow: [
          BoxShadow(color: Colors.black.withOpacity(0.3), offset: const Offset(0, -10), blurRadius: 20),
        ],
        border: const Border(
          top: BorderSide(color: Color(0xFF3E454D), width: 1.5),
          left: BorderSide(color: Color(0xFF3E454D), width: 1.5),
          right: BorderSide(color: Color(0xFF3E454D), width: 1.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 5,
              margin: const EdgeInsets.only(bottom: 20),
              decoration: BoxDecoration(
                color: Colors.grey[700],
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          
          Text(
            displayLocation, 
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900, color: Colors.white),
          ),
          const SizedBox(height: 24),
          
          Row(
            children: [
              SizedBox(
                width: 120,
                height: 120,
                child: PieChart(
                  PieChartData(
                    sectionsSpace: 3,
                    centerSpaceRadius: 25,
                    sections: [
                      PieChartSectionData(color: Colors.cyanAccent[400], value: rainRisk == 0 ? 1 : rainRisk, title: '', radius: 25, showTitle: false),
                      PieChartSectionData(color: Colors.tealAccent[400], value: tideRisk == 0 ? 1 : tideRisk, title: '', radius: 25, showTitle: false),
                      PieChartSectionData(color: Colors.amberAccent[400], value: riverRisk == 0 ? 1 : riverRisk, title: '', radius: 25, showTitle: false),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 24),
              
              Expanded(
                child: Column(
                  children: [
                    _buildTactileGauge("RAINFALL VULNERABILITY", rainRisk, Colors.cyanAccent[400]!),
                    const SizedBox(height: 16),
                    _buildTactileGauge("TIDAL BACKFLOW", tideRisk, Colors.tealAccent[400]!),
                    const SizedBox(height: 16),
                    _buildTactileGauge("RIVER SWELL", riverRisk, Colors.amberAccent[400]!),
                  ],
                ),
              )
            ],
          ),
          
          const SizedBox(height: 30),
          const Divider(height: 1, color: Color(0xFF3E454D)),
          const SizedBox(height: 20),
          
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: const Color(0xFF121417), 
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFF3E454D), width: 2),
            ),
            child: _buildNoahAnalysis(
              streetData['final_hazard_level'] ?? 0, 
              rainRisk, tideRisk, riverRisk,
              (streetData['elevation'] as num?)?.toDouble() ?? 1.5,
              (streetData['twi'] as num?)?.toDouble() ?? 10.0,
            ),
          ),
          const SizedBox(height: 10),
        ],
      ),
    );
  }

  Widget _buildTactileGauge(String label, double percent, Color activeColor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white54, letterSpacing: 0.5)),
            Text("${percent.toInt()}%", style: TextStyle(fontSize: 12, fontWeight: FontWeight.w900, color: activeColor)),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          height: 14,
          width: double.infinity,
          decoration: BoxDecoration(
            color: const Color(0xFF1A1D21), 
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.black, width: 1.5),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: percent / 100.0,
              child: Container(
                decoration: BoxDecoration(
                  color: activeColor,
                  borderRadius: BorderRadius.circular(10),
                  boxShadow: [
                    BoxShadow(color: activeColor.withOpacity(0.6), blurRadius: 6, offset: const Offset(0, 0)) 
                  ]
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildNoahAnalysis(int finalHazard, double rain, double tide, double river, double elev, double twi) {
    String primaryFactor = "Atmospheric Rainfall";
    if (tide > rain && tide > river) primaryFactor = "Tidal Backflow / Storm Surge";
    if (river > rain && river > tide) primaryFactor = "Tullahan River Overflow";

    String topoStatus = elev <= 1.5 
        ? "This sector rests in a geographical depression (${elev.toStringAsFixed(1)}m elevation), creating a natural sinkhole." 
        : "Despite a higher elevation (${elev.toStringAsFixed(1)}m), topological flow (TWI: ${twi.toStringAsFixed(1)}) channels surrounding water into this specific corridor.";
    
    if (elev >= 2.0 && twi < 12.0) {
      topoStatus = "This sector maintains a secure topological ridge (${elev.toStringAsFixed(1)}m elevation) with adequate drainage capacity (TWI: ${twi.toStringAsFixed(1)}).";
    }

    String summary = "";
    String impact = "";
    String advisory = "";
    Color hazardColor = Colors.greenAccent;

    if (finalHazard == 0) {
      summary = "System indicates stable hydrological conditions. Current environmental loads are safely below structural capacities.";
      impact = "No surface pooling detected. Roadways remain fully operational and infrastructure is secure.";
      advisory = "MAINTAIN NORMAL OPERATIONS. No immediate DRRM action required.";
      hazardColor = Colors.greenAccent;
    } 
    else if (finalHazard == 1) {
      summary = "Elevated risk parameters detected. System calculates an incoming structural load driven primarily by $primaryFactor.";
      impact = "Gutter-to-ankle deep inundation (0.2m - 0.5m) is highly probable. Drainage systems are operating near maximum capacity.";
      advisory = "MONITOR CLOSELY. Light vehicles should exercise caution. Susceptible to rapid degradation if weather intensifies.";
      hazardColor = Colors.orangeAccent;
    } 
    else {
      summary = "CRITICAL BREACH ANTICIPATED. The convergence of $primaryFactor has overwhelmed local hydrological defenses.";
      impact = "Severe, impassable structural flooding (0.5m - 1.5m+) projected. Waters may contain hazardous debris and unseen infrastructural damage.";
      advisory = "IMMEDIATE REROUTING REQUIRED. Sector is impassable to standard vehicles. Initiate localized DRRM protocols if residential.";
      hazardColor = Colors.redAccent;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildAnalysisSection("HYDROLOGICAL SUMMARY", summary, Colors.cyanAccent),
        const SizedBox(height: 12),
        _buildAnalysisSection("TOPOGRAPHICAL ANALYSIS", topoStatus, Colors.tealAccent),
        const SizedBox(height: 12),
        _buildAnalysisSection("PROJECTED IMPACT", impact, Colors.white),
        const SizedBox(height: 12),
        _buildAnalysisSection("SYSTEM ADVISORY", advisory, hazardColor),
      ],
    );
  }

  Widget _buildAnalysisSection(String title, String body, Color titleColor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          "> $title", 
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: titleColor, letterSpacing: 1.2)
        ),
        const SizedBox(height: 4),
        Text(
          body,
          style: const TextStyle(fontSize: 13, color: Colors.white70, height: 1.5, fontWeight: FontWeight.w400),
        ),
      ],
    );
  }
}